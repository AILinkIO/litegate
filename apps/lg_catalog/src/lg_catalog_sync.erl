%% @doc models.dev 同步（L0）。
%%
%% 所有同步请求串行经过本进程，避免并发覆盖；catalog_sync_interval_ms > 0 时定时同步（每次调度时重读，
%% 运行时修改下一轮生效；为 0 时每分钟检查一次是否开启）。
%% 每次同步在一个事务内整体替换 L0：写入新数据并删除上游已下架的供应商/模型。
%% 从网络拉取的同步要删除现有 L0 模型的 30% 以上时中止（防上游返回残缺 JSON 删掉大半目录），记为同步失败
%% （lg_alert 的 catalog_sync_failed 据此告警）；手动导入（import/1）是明确意图，不受此限。
%% L1 覆盖表永不触碰。同步进行中与最近一次结果记在 lg_meta 的 catalog_sync；导入超时可配置。
-module(lg_catalog_sync).
-behaviour(gen_server).

-include_lib("lg_core/include/lg_core.hrl").

-export([start_link/0, sync/0, sync/1, status/0, import/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-define(CHECK_MS, 60000).          %% 定时同步关闭时检查配置的间隔
-define(MAX_REMOVE_RATIO, 0.3).    %% 拉取的同步最多删除现有 L0 模型的比例

%%====================================================================
%% API
%%====================================================================

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

%% @doc 从配置的 catalog_url 同步。
-spec sync() -> {ok, map()} | {error, term()}.
sync() ->
    sync(lg_config:get(catalog_url)).

-spec sync(binary()) -> {ok, map()} | {error, term()}.
sync(Url) ->
    Timeout = lg_config:get(catalog_fetch_timeout_ms),
    gen_server:call(?MODULE, {sync, Url}, Timeout + 60000).

%% @doc 最近一次同步结果。
-spec status() -> map().
status() ->
    case lg_db:read(lg_meta, catalog_sync) of
        {ok, #lg_meta{value = V}} ->
            Running = maps:get(status, V, never) =:= running,
            V#{running => Running};
        not_found -> #{status => never, running => false}
    end.

%% @doc 直接导入 models.dev 格式的 JSON（离线环境 / 测试）。
-spec import(binary()) -> {ok, map()} | {error, term()}.
import(Json) ->
    Timeout = lg_config:get(catalog_import_timeout_ms),
    gen_server:call(?MODULE, {import, Json}, Timeout).

%%====================================================================
%% gen_server
%%====================================================================

init([]) ->
    clear_stale_running(),
    schedule(),
    {ok, #{}}.

handle_call({sync, Url}, _From, State) ->
    {reply, run(Url, fun() -> fetch(Url) end), State};
handle_call({import, Json}, _From, State) ->
    {reply, run(import, fun() -> {ok, Json} end), State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(periodic, State) ->
    Url = lg_config:get(catalog_url),
    _ = run(Url, fun() -> fetch(Url) end),
    schedule(),
    {noreply, State};
handle_info(check, State) ->
    schedule(),
    {noreply, State};
handle_info(_Msg, State) ->
    {noreply, State}.

%%====================================================================
%% 内部函数
%%====================================================================

%% 每次调度时重读间隔：> 0 按间隔同步；关闭时每分钟检查一次，开启后按新间隔调度
schedule() ->
    case lg_config:get(catalog_sync_interval_ms) of
        N when is_integer(N), N > 0 ->
            _ = erlang:send_after(N, self(), periodic),
            ok;
        _ ->
            _ = erlang:send_after(?CHECK_MS, self(), check),
            ok
    end.

run(Source, Fetch) ->
    Start = lg_time:now_ms(),
    mark_running(Source, Start),
    %% 拉取的同步限制删除比例；手动导入不限
    MaxRemove = case Source of import -> 1.0; _ -> ?MAX_REMOVE_RATIO end,
    Result = case Fetch() of
                 {ok, Body} -> apply_json(Body, Start, MaxRemove);
                 {error, _} = Err -> Err
             end,
    Status = case Result of
                 {ok, Stats} ->
                     logger:notice("catalog synced from ~s: ~p", [src(Source), Stats]),
                     Stats#{status => ok};
                 {error, Reason} ->
                     logger:error("catalog sync from ~s failed: ~p", [src(Source), Reason]),
                     (status())#{status => error, error => iolist_to_binary(
                                                               io_lib:format("~0p", [Reason]))}
             end,
    ok = lg_db:write(#lg_meta{key = catalog_sync,
                              value = maps:merge(Status, #{running => false,
                                                           at => Start, source => src(Source),
                                                           duration_ms => lg_time:now_ms() - Start})}),
    Result.

src(import) -> <<"import">>;
src(Url) -> Url.

%% 重启后不存在“还在进行”的同步；保留源地址方便排查
clear_stale_running() ->
    case lg_db:read(lg_meta, catalog_sync) of
        {ok, #lg_meta{value = V = #{status := running}}} ->
            ok = lg_db:write(#lg_meta{key = catalog_sync,
                                      value = V#{status => error, error => <<"interrupted">>}});
        _ ->
            ok
    end.

%% 同步可能耗时很长，控制台离开页面再回来时要能从 status 看到任务仍在进行
mark_running(Source, Start) ->
    Previous = case lg_db:read(lg_meta, catalog_sync) of
                   {ok, #lg_meta{value = V}} -> maps:remove(error, V);
                   not_found -> #{}
               end,
    ok = lg_db:write(#lg_meta{key = catalog_sync,
                              value = Previous#{status => running, source => src(Source), at => Start,
                                                duration_ms => 0}}).

fetch(Url) ->
    Timeout = lg_config:get(catalog_fetch_timeout_ms),
    %% 系统没有 CA 证书时 cacerts_get/0 会崩溃，转成同步失败而不是让 gen_server 崩溃（接口 500）
    try tls_opts() of
        Tls ->
            UA = [{"user-agent", binary_to_list(U)} || U <- [lg_config:get(user_agent)], is_binary(U), U =/= <<>>],
            Req = {binary_to_list(Url), [{"accept", "application/json"} | UA]},
            HttpOpts = [{timeout, Timeout}, {connect_timeout, 10000}, {ssl, Tls}],
            case httpc:request(get, Req, HttpOpts, [{body_format, binary}]) of
                {ok, {{_, 200, _}, _Headers, Body}} -> {ok, Body};
                {ok, {{_, Code, _}, _Headers, _Body}} -> {error, {http_status, Code}};
                {error, Reason} -> {error, Reason}
            end
    catch
        _:_ -> {error, no_cacerts}
    end.

tls_opts() ->
    [{verify, verify_peer},
     {cacerts, public_key:cacerts_get()},
     {depth, 4},
     {customize_hostname_check,
      [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]}].

apply_json(Body, Now, MaxRemove) ->
    try json:decode(Body) of
        Data when is_map(Data) -> replace_l0(normalize(Data, Now), MaxRemove);
        _ -> {error, not_an_object}
    catch
        error:Reason -> {error, {bad_json, Reason}}
    end.

%% models.dev：#{ProviderId => #{id, name, npm, api, env, doc, models => #{ModelId => Info}}}
normalize(Data, Now) ->
    maps:fold(
      fun(Pid, P, {Ps, Ms}) when is_map(P) ->
              Prov = #lg_catalog_provider{
                        id = Pid,
                        name = bin(maps:get(<<"name">>, P, Pid), Pid),
                        npm = bin(maps:get(<<"npm">>, P, undefined), undefined),
                        api = bin(maps:get(<<"api">>, P, undefined), undefined),
                        env = [E || E <- list(maps:get(<<"env">>, P, [])), is_binary(E)],
                        doc = bin(maps:get(<<"doc">>, P, undefined), undefined),
                        synced_at = Now},
              Models = [#lg_catalog_model{key = {Pid, Mid}, provider = Pid,
                                          info = maps:remove(<<"id">>, Info),
                                          synced_at = Now}
                        || {Mid, Info} <- maps:to_list(map(maps:get(<<"models">>, P, #{}))),
                           is_map(Info)],
              {[Prov | Ps], Models ++ Ms};
         (_, _, Acc) ->
              Acc
      end, {[], []}, Data).

replace_l0({Providers, Models}, _MaxRemove) when Providers =:= [] ->
    {error, {empty_catalog, length(Models)}};
replace_l0({Providers, Models}, MaxRemove) ->
    NewP = sets:from_list([Id || #lg_catalog_provider{id = Id} <- Providers]),
    NewM = sets:from_list([K || #lg_catalog_model{key = K} <- Models]),
    %% 只写内容变化的记录，避免每次同步重写全部模型撑大 mnesia 日志
    ChangedP = [P || P <- Providers, changed(P)],
    ChangedM = [M || M <- Models, changed(M)],
    Tx = fun() ->
                 mnesia:write_lock_table(lg_catalog_provider),
                 mnesia:write_lock_table(lg_catalog_model),
                 StaleP = [K || K <- mnesia:all_keys(lg_catalog_provider),
                                not sets:is_element(K, NewP)],
                 AllM = mnesia:all_keys(lg_catalog_model),
                 StaleM = [K || K <- AllM, not sets:is_element(K, NewM)],
                 %% 删除比例过高：多半是上游返回了残缺数据，中止，现有目录不动
                 Total = length(AllM),
                 case Total > 0 andalso length(StaleM) > Total * MaxRemove of
                     true -> mnesia:abort({too_many_removals, #{removed_models => length(StaleM), existing_models => Total,
                                                                new_models => length(Models)}});
                     false -> ok
                 end,
                 [mnesia:delete({lg_catalog_provider, K}) || K <- StaleP],
                 [mnesia:delete({lg_catalog_model, K}) || K <- StaleM],
                 [mnesia:write(P) || P <- ChangedP],
                 [mnesia:write(M) || M <- ChangedM],
                 #{providers => length(Providers), models => length(Models),
                   changed_providers => length(ChangedP), changed_models => length(ChangedM),
                   removed_providers => length(StaleP), removed_models => length(StaleM)}
         end,
    lg_db:transaction(Tx).

%% synced_at 表示该条最后一次内容变化的时间
changed(#lg_catalog_provider{id = Id} = New) ->
    case lg_db:read(lg_catalog_provider, Id) of
        {ok, Old} -> Old#lg_catalog_provider{synced_at = 0} =/= New#lg_catalog_provider{synced_at = 0};
        not_found -> true
    end;
changed(#lg_catalog_model{key = K, info = Info}) ->
    case lg_db:read(lg_catalog_model, K) of
        {ok, #lg_catalog_model{info = Info}} -> false;
        _ -> true
    end.

bin(V, _) when is_binary(V) -> V;
bin(_, Default) -> Default.

list(L) when is_list(L) -> L;
list(_) -> [].

map(M) when is_map(M) -> M;
map(_) -> #{}.
