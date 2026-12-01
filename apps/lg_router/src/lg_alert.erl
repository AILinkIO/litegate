%% @doc 告警：接收各处上报的事件，按规则判定、去重后异步发送到渠道，记录通知历史（lg_store alerts）。
%%
%% 事件来源：
%% - upstream_down：lg_health:record/4 每次上游尝试后上报；目标连续失败（不含请求错误 client）达到阈值时告警一次，
%%   恢复成功后持续 alert_recover_ms 没有再失败才发恢复通知（期间又失败视为仍在故障，不重复告警）；
%%   同一目标、规则恢复后静默期 alert_silence_ms 内再次故障不再通知（其恢复也不通知）
%% - budget：lg_budget:add/3 累计花费后上报；本期已用比例达到阈值时每个周期告警一次
%% - plan_quota：lg_plan 查询额度后上报；窗口已用比例达到阈值时每个窗口周期告警一次（用尽为 critical），
%%   已告警的窗口重置后发恢复通知
%% - catalog_sync_failed：每分钟检查 lg_meta 的 catalog_sync，出现新的失败时告警（静默期内不重复）
%% 发送由一个独立的发送进程按产生顺序依次进行（恢复通知不会先于告警到达），每个渠道失败重试 3 次
%% （1s、2s 间隔）；发送结果写回通知记录。发送队列超过 ?SENDER_MAX 条时新通知直接记为 dropped
%% 并计数 litegate_alert_dropped_total（渠道长期不可达时邮箱有界）。
%% 上报接口先查规则缓存（lg_alerts:has_rules/1），该事件没有启用规则时直接返回、不投递。
%% 通知文案语言由运行参数 alert_language（zh | en）决定，生成通知时读取，改了立即生效。
-module(lg_alert).
-behaviour(gen_server).

-include_lib("lg_core/include/lg_core.hrl").

-export([start_link/0, target_result/3, budget/4, plan_status/3, balance_status/3,
         login_brute_force/3, redact_ner_failed/2, test_channel/1, history/1, flush/0]).
-export([lang/0, copy/3]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-define(CHECK_MS, 60000).
-define(SENDER_MAX, 1000).
-define(FAILS_TTL_MS, 86400000).   %% 连续失败计数 24 小时没有更新即清掉

-record(st, {
    fired = #{} :: #{term() => non_neg_integer()},        %% 去重键 → 发送时间
    fails = #{} :: #{term() => {non_neg_integer(), non_neg_integer()}}, %% 目标 → {连续失败次数, 最近失败时间}
    down = #{} :: #{{term(), binary()} => alerted | silent}, %% {目标, 规则} → 已告警（silent：静默期内未通知）、待恢复
    recovering = #{} :: #{term() => non_neg_integer()},   %% 故障中的目标 → 开始恢复的时间（等 alert_recover_ms）
    plan = #{} :: #{{binary(), binary(), binary()} => true}, %% {凭证, 窗口, 规则} → 已告警、待恢复
    low = #{} :: #{{binary(), binary()} => true},          %% {凭证, 规则} → 余额已告警、待恢复
    catalog_at = 0 :: non_neg_integer(),                  %% 已处理的最近一次目录同步失败时间
    ner_fails = [] :: [non_neg_integer()],                %% 最近 1 分钟内脱敏识别失败的时间（新的在前）
    sender :: pid() | undefined
}).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

%% @doc 一次上游尝试的结果（lg_health 调用）。
-spec target_result({binary(), binary()}, ok | atom(), binary() | undefined) -> ok.
target_result(Target, Outcome, Msg) ->
    cast(upstream_down, {target, Target, Outcome, Msg}).

%% @doc 某作用域预算的本期花费（lg_budget 调用）。
-spec budget(lg_budget_scope(), day | week | month, float(), number()) -> ok.
budget(Scope, Period, Spent, Max) ->
    cast(budget, {budget, Scope, Period, Spent, Max}).

%% @doc 套餐凭证的最新额度状态（lg_plan 调用）。
-spec plan_status(binary(), binary(), map()) -> ok.
plan_status(CredId, Name, Status) ->
    cast(plan_quota, {plan, CredId, Name, Status}).

%% @doc 按量付费凭证的最新余额（lg_balance 调用）；Status 带 amount、currency、alert_below。
-spec balance_status(binary(), binary(), map()) -> ok.
balance_status(CredId, Name, Status) ->
    cast(balance_low, {balance, CredId, Name, Status}).

%% @doc 登录冷却被触发时上报（lg_login_guard 调用）。
-spec login_brute_force(binary(), inet:ip_address(), pos_integer()) -> ok.
login_brute_force(Username, PeerIp, Failures) ->
    cast(login_brute_force, {login_brute_force, Username, PeerIp, Failures}).

%% @doc 脱敏的小模型识别失败一次（lg_web_llm 调用）：Kind = timeout | error，Action = rules | blocked。
-spec redact_ner_failed(timeout | error, rules | blocked) -> ok.
redact_ner_failed(Kind, Action) ->
    cast(redact_ner_failed, {redact_ner_failed, Kind, Action}).

%% 该事件没有启用的规则时不投递（热路径：每次上游尝试、每次计费都会上报）
cast(Event, Msg) ->
    case lg_alerts:has_rules(Event) of
        true -> gen_server:cast(?MODULE, Msg);
        false -> ok
    end.

%% @doc 向渠道发送测试消息（同步，不重试，不记录）。
-spec test_channel(binary()) -> ok | {error, binary() | not_found}.
test_channel(Id) ->
    case lg_alerts:channel(Id) of
        {ok, C} ->
            {Title, Text} = copy(lang(), test, []),
            lg_notify:send(C, #{event => test, level => info, title => Title, text => Text, ts => lg_time:now_ms()});
        not_found ->
            {error, not_found}
    end.

-spec history(pos_integer()) -> [map()].
history(Limit) ->
    lg_store:alerts(Limit).

%% @doc 等待已投递的事件处理完（测试用）。
-spec flush() -> ok.
flush() ->
    gen_server:call(?MODULE, flush).

%%====================================================================
%% gen_server
%%====================================================================

init([]) ->
    erlang:send_after(?CHECK_MS, self(), check),
    ok = lg_alerts:refresh_rules(),
    Sender = spawn_link(fun sender_loop/0),
    put(sender, Sender),
    %% 启动前已有的同步失败不再告警
    At = case lg_db:read(lg_meta, catalog_sync) of
             {ok, #lg_meta{value = #{at := T}}} -> T;
             _ -> 0
         end,
    {ok, #st{catalog_at = At, sender = Sender}}.

%% 等发送进程处理完已排队的通知
handle_call(flush, _From, #st{sender = P} = S) ->
    Ref = make_ref(),
    P ! {flush, self(), Ref},
    receive {Ref, done} -> ok after 30000 -> ok end,
    {reply, ok, S}.

handle_cast({target, T, Outcome, Msg}, S) ->
    {noreply, on_target(T, Outcome, Msg, S)};
handle_cast({budget, Scope, Period, Spent, Max}, S) ->
    {noreply, on_budget(Scope, Period, Spent, Max, S)};
handle_cast({plan, CredId, Name, Status}, S) ->
    {noreply, on_plan(CredId, Name, Status, S)};
handle_cast({balance, CredId, Name, Status}, S) ->
    {noreply, on_balance(CredId, Name, Status, S)};
handle_cast({login_brute_force, Username, PeerIp, Failures}, S) ->
    {noreply, on_login_brute_force(Username, PeerIp, Failures, S)};
handle_cast({redact_ner_failed, Kind, Action}, S) ->
    {noreply, on_redact_ner_failed(Kind, Action, S)}.

handle_info(check, S) ->
    erlang:send_after(?CHECK_MS, self(), check),
    {noreply, prune(check_catalog(S))};
handle_info({recover, T, Since}, #st{recovering = Rec} = S) ->
    case maps:find(T, Rec) of
        {ok, Since} -> {noreply, recover(T, S#st{recovering = maps:remove(T, Rec)})};
        _ -> {noreply, S}                  %% 等待期间又失败过
    end;
handle_info(_Msg, S) ->
    {noreply, S}.

%%====================================================================
%% 事件判定
%%====================================================================

%% 请求本身的错误（4xx）不算上游故障
on_target(_T, client, _Msg, S) ->
    S;
on_target(T, ok, _Msg, #st{fails = F, down = D, recovering = Rec} = S) ->
    S1 = S#st{fails = maps:remove(T, F)},
    case not maps:is_key(T, Rec) andalso lists:any(fun({T1, _}) -> T1 =:= T end, maps:keys(D)) of
        false ->
            S1;
        true ->
            %% 持续健康 alert_recover_ms 才发恢复通知（{recover, T, Since} 到期时仍未再失败）
            case lg_config:get(alert_recover_ms) of
                Ms when is_integer(Ms), Ms > 0 ->
                    Now = lg_time:now_ms(),
                    erlang:send_after(Ms, self(), {recover, T, Now}),
                    S1#st{recovering = Rec#{T => Now}};
                _ ->
                    recover(T, S1)
            end
    end;
on_target(T, Kind, Msg, #st{fails = F, down = D, recovering = Rec, fired = Fired} = S) ->
    Now = lg_time:now_ms(),
    {N0, _} = maps:get(T, F, {0, 0}),
    N = N0 + 1,
    New = [R || #lg_alert_rule{id = Id, threshold = Th} = R <- lg_alerts:rules(upstream_down),
                N >= Th, not maps:is_key({T, Id}, D)],
    S1 = S#st{fails = F#{T => {N, Now}}, recovering = maps:remove(T, Rec)},
    case New of
        [] ->
            S1;
        _ ->
            %% 同一目标、规则上次告警还在静默期内：只记为故障、不通知（其恢复也不通知）
            Silence = lg_config:get(alert_silence_ms),
            {Loud, Quiet} = lists:partition(fun(#lg_alert_rule{id = Id}) ->
                                                    case maps:find({upstream_down, T, Id}, Fired) of
                                                        {ok, At} -> Now - At >= Silence;
                                                        error -> true
                                                    end
                                            end, New),
            _ = case Loud of
                    [] -> ok;
                    _ ->
                        %% 文本只在确定要发时格式化
                        {Title, Text} = copy(lang(), upstream_down,
                                             [target_name(T), N, Kind, case Msg of undefined -> <<>>; _ -> Msg end]),
                        [notify(upstream_down, critical, Title, Text,
                                (target_data(T))#{failures => N, kind => Kind}, Cs)
                         || #lg_alert_rule{channels = Cs} <- Loud]
                end,
            S1#st{down = maps:merge(D, maps:from_list([{{T, Id}, alerted} || #lg_alert_rule{id = Id} <- Loud]
                                                       ++ [{{T, Id}, silent} || #lg_alert_rule{id = Id} <- Quiet])),
                  fired = maps:merge(Fired, maps:from_list([{{upstream_down, T, Id}, Now}
                                                            || #lg_alert_rule{id = Id} <- Loud]))}
    end.

%% 目标恢复：通知过故障的规则发恢复通知（规则已删除或停用时不发）
recover(T, #st{down = D} = S) ->
    Recovered = [{R, V} || {{T1, R}, V} <- maps:to_list(D), T1 =:= T],
    _ = case [R || {R, alerted} <- Recovered] of
            [] -> ok;
            Rs ->
                {Title, Text} = copy(lang(), upstream_recovered, [target_name(T)]),
                [notify(upstream_down, info, Title, Text, target_data(T), channels_of(R)) || R <- Rs]
        end,
    S#st{down = maps:without([{T, R} || {R, _} <- Recovered], D)}.

on_budget(Scope, Period, Spent, Max, #st{fired = Fired} = S) when Max > 0 ->
    Pct = Spent / Max * 100,
    PStart = lg_budget:period_start(Period, lg_time:now_ms()),
    Hit = [R || #lg_alert_rule{id = Id, threshold = Th} = R <- lg_alerts:rules(budget),
                Pct >= Th, not maps:is_key({budget, Scope, PStart, Id}, Fired)],
    _ = [begin
             L = lang(),
             {Title, Text} = copy(L, budget, [scope_name(L, Scope), Period, float(Spent), float(Max), Pct, Th]),
             notify(budget, case Pct >= 100 of true -> critical; false -> warning end, Title, Text,
                    #{scope => scope_json(Scope), period => Period, spent_usd => Spent, max_usd => Max}, Cs)
         end
         || #lg_alert_rule{threshold = Th, channels = Cs} <- Hit],
    Now = lg_time:now_ms(),
    S#st{fired = maps:merge(Fired, maps:from_list([{{budget, Scope, PStart, Id}, Now}
                                                   || #lg_alert_rule{id = Id} <- Hit]))};
on_budget(_Scope, _Period, _Spent, _Max, S) ->
    S.

on_plan(CredId, Name, #{windows := Ws}, #st{fired = Fired, plan = P} = S) ->
    Now = lg_time:now_ms(),
    Rules = lg_alerts:rules(plan_quota),
    %% 达到阈值：每个窗口周期（按重置时刻区分）每条规则一次
    Hit = [{R, W} || #lg_alert_rule{id = Id, threshold = Th} = R <- Rules,
                     #{name := WN, used_pct := U, resets_at := At} = W <- Ws,
                     U >= Th, not maps:is_key({plan, CredId, WN, At, Id}, Fired)],
    _ = [begin
             L = lang(),
             {Title, Text} = copy(L, plan_quota, [Name, WN, U, Th, fmt_time(L, At)]),
             notify(plan_quota, case U >= 100 of true -> critical; false -> warning end, Title, Text,
                    #{credential => CredId, window => WN, used_pct => U, resets_at => At}, Cs)
         end
         || {#lg_alert_rule{threshold = Th, channels = Cs}, #{name := WN, used_pct := U, resets_at := At}} <- Hit],
    P1 = maps:merge(P, maps:from_list([{{CredId, WN, Id}, true}
                                       || {#lg_alert_rule{id = Id}, #{name := WN}} <- Hit])),
    %% 已告警的窗口回落到阈值以下（窗口已重置）：恢复通知
    Recovered = [{K, R} || {CId, WN, Id} = K <- maps:keys(P1), CId =:= CredId,
                           #lg_alert_rule{id = Id1, threshold = Th} = R <- Rules, Id1 =:= Id,
                           [U || #{name := WN1, used_pct := U} <- Ws, WN1 =:= WN, U < Th] =/= []],
    _ = [begin
             {Title, Text} = copy(lang(), plan_recovered, [Name, WN]),
             notify(plan_quota, info, Title, Text, #{credential => CredId, window => WN}, Cs)
         end
         || {{_, WN, _}, #lg_alert_rule{channels = Cs}} <- Recovered],
    S#st{fired = maps:merge(Fired, maps:from_list([{{plan, CredId, WN, At, Id}, Now}
                                                   || {#lg_alert_rule{id = Id}, #{name := WN, resets_at := At}} <- Hit])),
         plan = maps:without([K || {K, _} <- Recovered], P1)};
on_plan(_CredId, _Name, _Status, S) ->
    S.

%% 余额低于凭证的告警线：每条规则通知一次，回到告警线以上时发恢复通知
on_balance(CredId, Name, #{amount := A, currency := Cur, alert_below := Below}, #st{low = Low} = S)
  when is_number(A), is_number(Below) ->
    Rules = lg_alerts:rules(balance_low),
    Amount = fun() -> unicode:characters_to_binary(io_lib:format("~.2f ~ts", [float(A), Cur])) end,  %% 发送时才格式化
    case A < Below of
        true ->
            New = [R || #lg_alert_rule{id = Id} = R <- Rules, not maps:is_key({CredId, Id}, Low)],
            _ = [begin
                     {Title, Text} = copy(lang(), balance_low, [Name, Amount(), Below]),
                     notify(balance_low, case A =< 0 of true -> critical; false -> warning end, Title, Text,
                            #{credential => CredId, amount => A, currency => Cur, alert_below => Below}, Cs)
                 end
                 || #lg_alert_rule{channels = Cs} <- New],
            S#st{low = maps:merge(Low, maps:from_list([{{CredId, Id}, true} || #lg_alert_rule{id = Id} <- New]))};
        false ->
            Recovered = [R || #lg_alert_rule{id = Id} = R <- Rules, maps:is_key({CredId, Id}, Low)],
            _ = [begin
                     {Title, Text} = copy(lang(), balance_recovered, [Name, Amount()]),
                     notify(balance_low, info, Title, Text, #{credential => CredId, amount => A, currency => Cur}, Cs)
                 end
                 || #lg_alert_rule{channels = Cs} <- Recovered],
            S#st{low = maps:without([{CredId, Id} || #lg_alert_rule{id = Id} <- Recovered], Low)}
    end;
on_balance(_CredId, _Name, _Status, S) ->
    S.

on_login_brute_force(Username, PeerIp, Failures, S) ->
    Peer = unicode:characters_to_binary(inet:ntoa(PeerIp)),
    _ = case lg_alerts:rules(login_brute_force) of
            [] -> ok;
            Rules ->
                {Title, Text} = copy(lang(), login_brute_force, [Peer, Username, Failures]),
                [notify(login_brute_force, warning, Title, Text,
                        #{username => Username, peer => Peer, failures => Failures}, Cs)
                 || #lg_alert_rule{channels = Cs} <- Rules]
        end,
    S.

%% 1 分钟内失败次数达到规则阈值 ⇒ 告警；同一规则静默期（alert_silence_ms）内不重复
on_redact_ner_failed(Kind, Action, #st{ner_fails = Fs0, fired = Fired} = S) ->
    Now = lg_time:now_ms(),
    Fs = [Now | [T || T <- Fs0, Now - T < 60000]],
    Silence = lg_config:get(alert_silence_ms),
    Due = [R || #lg_alert_rule{id = Id} = R <- lg_alerts:rules(redact_ner_failed),
                length(Fs) >= threshold(R), Now - maps:get({redact_ner, Id}, Fired, 0) >= Silence],
    {Title, Text} = copy(lang(), redact_ner_failed, [length(Fs), Kind, Action]),
    _ = [notify(redact_ner_failed, warning, Title, Text, #{failures => length(Fs), kind => Kind, action => Action}, Cs)
         || #lg_alert_rule{channels = Cs} <- Due],
    S#st{ner_fails = Fs, fired = lists:foldl(fun(#lg_alert_rule{id = Id}, F) -> F#{{redact_ner, Id} => Now} end, Fired, Due)}.

threshold(#lg_alert_rule{threshold = T}) when is_number(T) -> T;
threshold(_) -> lg_alerts:default_threshold(redact_ner_failed).

check_catalog(#st{catalog_at = Last, fired = Fired} = S) ->
    case lg_db:read(lg_meta, catalog_sync) of
        {ok, #lg_meta{value = #{status := error, at := At} = V}} when At > Last ->
            Silence = lg_config:get(alert_silence_ms),
            Now = lg_time:now_ms(),
            case Now - maps:get(catalog, Fired, 0) >= Silence of
                true ->
                    {Title, _} = copy(lang(), catalog_sync_failed, []),
                    _ = [notify(catalog_sync_failed, warning, Title,
                                maps:get(error, V, <<>>), #{source => maps:get(source, V, null)}, Cs)
                         || #lg_alert_rule{channels = Cs} <- lg_alerts:rules(catalog_sync_failed)],
                    S#st{catalog_at = At, fired = Fired#{catalog => Now}};
                false ->
                    S#st{catalog_at = At}
            end;
        _ ->
            S
    end.

%% 去重记录只保留 40 天（预算月周期）；连续失败计数 24 小时没有更新即清掉（通配模型名下的目标不会无限累积）；
%% 规则已删除或停用的故障记录一并清掉
prune(#st{fired = F, fails = Fails, down = D} = S) ->
    Now = lg_time:now_ms(),
    Cutoff = Now - 40 * 86400000,
    Rules = [Id || #lg_alert_rule{id = Id} <- lg_alerts:rules(upstream_down)],
    S#st{fired = maps:filter(fun(_, T) -> T >= Cutoff end, F),
         fails = maps:filter(fun(_, {_, At}) -> At >= Now - ?FAILS_TTL_MS end, Fails),
         down = maps:filter(fun({_, R}, _) -> lists:member(R, Rules) end, D)}.

%%====================================================================
%% 发送
%%====================================================================

channels_of(RuleId) ->
    case [Cs || #lg_alert_rule{id = Id, channels = Cs} <- lg_alerts:rules(upstream_down), Id =:= RuleId] of
        [Cs | _] -> Cs;
        [] -> []
    end.

notify(_Event, _Level, _Title, _Text, _Data, []) ->
    ok;
notify(Event, Level, Title, Text, Data, ChannelIds) ->
    Channels = [C || Id <- ChannelIds, {ok, #lg_channel{enabled = true} = C} <- [lg_alerts:channel(Id)]],
    Now = lg_time:now_ms(),
    Msg = #{event => Event, level => Level, title => Title, text => Text, ts => Now, data => Data},
    Rec = Msg#{id => lg_id:new(<<"alert">>), seq => erlang:unique_integer([monotonic, positive]),
               deliveries => [#{channel => Id, channel_name => N, status => pending} || #lg_channel{id = Id, name = N} <- Channels]},
    Sender = get(sender),
    _ = case erlang:process_info(Sender, message_queue_len) of
            {message_queue_len, L} when L >= ?SENDER_MAX ->
                %% 发送进程积压（渠道不可达、逐条重试）：本条不排队，记录为 dropped
                lg_metrics:inc(litegate_alert_dropped_total, []),
                ok = lg_store:alert_put(Rec#{deliveries => [D#{status => dropped, error => <<"sender queue full">>}
                                                            || D <- maps:get(deliveries, Rec)]}),
                logger:warning("alert ~s dropped (sender queue full): ~ts", [Event, Title]);
            _ ->
                ok = lg_store:alert_put(Rec),
                logger:warning("alert ~s: ~ts ~ts", [Event, Title, Text]),
                Sender ! {send, Rec, Channels, Msg}
        end,
    ok.

sender_loop() ->
    receive
        {send, Rec, Channels, Msg} ->
            Ds = [deliver(C, Msg, 3) || C <- Channels],
            ok = lg_store:alert_put(Rec#{deliveries => Ds});
        {flush, From, Ref} ->
            From ! {Ref, done}
    end,
    sender_loop().

deliver(#lg_channel{id = Id, name = N} = C, Msg, Tries) ->
    case catch lg_notify:send(C, Msg) of
        ok ->
            #{channel => Id, channel_name => N, status => ok};
        Err when Tries > 1 ->
            timer:sleep((4 - Tries) * 1000),
            logger:notice("alert delivery to ~s failed (~p), retrying", [Id, Err]),
            deliver(C, Msg, Tries - 1);
        Err ->
            #{channel => Id, channel_name => N, status => error,
              error => case Err of {error, B} when is_binary(B) -> B; _ -> iolist_to_binary(io_lib:format("~0p", [Err])) end}
    end.

%%====================================================================
%% 文案（alert_language：zh | en）
%%====================================================================

%% @doc 通知文案语言：运行参数 alert_language 以 en 开头为英文，其余（缺省 zh）为中文。
-spec lang() -> zh | en.
lang() ->
    case lg_config:get(alert_language) of
        <<"en", _/binary>> -> en;
        "en" ++ _ -> en;
        _ -> zh
    end.

%% @doc 各事件的 {标题, 正文}。
-spec copy(zh | en, atom(), list()) -> {binary(), binary()}.
copy(zh, test, []) ->
    {<<"测试消息"/utf8>>, <<"LiteGate 告警渠道配置正确。"/utf8>>};
copy(en, test, []) ->
    {<<"Test message">>, <<"LiteGate alert channel is configured correctly.">>};
copy(zh, upstream_down, [Name, N, Kind, Msg]) ->
    {<<"上游故障："/utf8, Name/binary>>, fmt("连续失败 ~b 次，最近错误：~ts ~ts", [N, Kind, Msg])};
copy(en, upstream_down, [Name, N, Kind, Msg]) ->
    {<<"Upstream down: ", Name/binary>>,
     fmt("~b consecutive failure~ts, last error: ~ts ~ts", [N, plural(N), Kind, Msg])};
copy(zh, upstream_recovered, [Name]) ->
    {<<"上游已恢复："/utf8, Name/binary>>, <<"目标恢复正常响应。"/utf8>>};
copy(en, upstream_recovered, [Name]) ->
    {<<"Upstream recovered: ", Name/binary>>, <<"The target is responding normally again.">>};
copy(zh, budget, [Scope, Period, Spent, Max, Pct, Th]) ->
    {<<"预算告警："/utf8, Scope/binary>>,
     fmt("本~ts已用 $~.4f / $~.2f（~.1f%），达到阈值 ~p%", [period_name(zh, Period), Spent, Max, Pct, Th])};
copy(en, budget, [Scope, Period, Spent, Max, Pct, Th]) ->
    {<<"Budget alert: ", Scope/binary>>,
     fmt("~ts: $~.4f / $~.2f used (~.1f%), reached the ~p% threshold", [period_name(en, Period), Spent, Max, Pct, Th])};
copy(zh, plan_quota, [Name, WN, U, Th, At]) ->
    {<<"套餐额度"/utf8, (case U >= 100 of true -> <<"用尽："/utf8>>; false -> <<"告警："/utf8>> end)/binary, Name/binary>>,
     fmt("~ts 窗口已用 ~p%（阈值 ~p%），~ts 重置", [WN, U, Th, At])};
copy(en, plan_quota, [Name, WN, U, Th, At]) ->
    {<<(case U >= 100 of true -> <<"Plan quota exhausted: ">>; false -> <<"Plan quota alert: ">> end)/binary, Name/binary>>,
     fmt("~ts window ~p% used (threshold ~p%), resets ~ts", [WN, U, Th, At])};
copy(zh, plan_recovered, [Name, WN]) ->
    {<<"套餐额度已恢复："/utf8, Name/binary>>, <<WN/binary, " 窗口已重置"/utf8>>};
copy(en, plan_recovered, [Name, WN]) ->
    {<<"Plan quota recovered: ", Name/binary>>, <<WN/binary, " window has reset">>};
copy(zh, balance_low, [Name, Amount, Below]) ->
    {<<"余额不足："/utf8, Name/binary>>, fmt("当前余额 ~ts，低于告警线 ~p", [Amount, Below])};
copy(en, balance_low, [Name, Amount, Below]) ->
    {<<"Low balance: ", Name/binary>>, fmt("Current balance ~ts, below the alert threshold ~p", [Amount, Below])};
copy(zh, balance_recovered, [Name, Amount]) ->
    {<<"余额已恢复："/utf8, Name/binary>>, <<"当前余额 "/utf8, Amount/binary>>};
copy(en, balance_recovered, [Name, Amount]) ->
    {<<"Balance recovered: ", Name/binary>>, <<"Current balance ", Amount/binary>>};
copy(zh, login_brute_force, [Peer, User, N]) ->
    {<<"控制台登录疑似爆破"/utf8>>, fmt("来源 ~ts 的账号 ~ts 连续失败 ~b 次，已进入临时冷却。", [Peer, User, N])};
copy(en, login_brute_force, [Peer, User, N]) ->
    {<<"Possible console login brute force">>,
     fmt("Account ~ts from ~ts failed ~b time~ts in a row and is temporarily locked out.", [User, Peer, N, plural(N)])};
copy(zh, catalog_sync_failed, []) ->
    {<<"模型目录同步失败"/utf8>>, <<>>};
copy(en, catalog_sync_failed, []) ->
    {<<"Model catalog sync failed">>, <<>>};
copy(zh, redact_ner_failed, [N, Kind, Action]) ->
    {<<"脱敏识别失败"/utf8>>,
     fmt("最近 1 分钟本地小模型识别失败 ~b 次（最近一次：~ts），~ts。", [N, case Kind of timeout -> "超时"; _ -> "出错" end,
                                                  case Action of blocked -> "请求已被拦下"; _ -> "已按规则脱敏放行"
                                                  end])};
copy(en, redact_ner_failed, [N, Kind, Action]) ->
    {<<"Redaction detection failing">>,
     fmt("The local small model failed ~b time~ts in the last minute (latest: ~ts); ~ts.",
         [N, plural(N), Kind, case Action of blocked -> "requests were blocked"; _ -> "requests went out with rule-based redaction only" end])}.

fmt(F, Args) -> unicode:characters_to_binary(io_lib:format(F, Args)).

plural(1) -> "";
plural(_) -> "s".

target_name({C, M}) ->
    Name = case lg_credentials:get(C) of
               {ok, #lg_credential{name = N}} -> N;
               not_found -> C
           end,
    <<Name/binary, " / ", M/binary>>.

target_data({C, M}) -> #{credential => C, upstream_model => M}.

scope_name(_, {key, Id}) ->
    case lg_api_keys:get(Id) of
        {ok, #lg_api_key{name = N}} -> <<"API Key "/utf8, N/binary>>;
        _ -> <<"API Key ", Id/binary>>
    end;
scope_name(zh, {tag, T}) -> <<"标签 "/utf8, T/binary>>;
scope_name(en, {tag, T}) -> <<"tag ", T/binary>>;
scope_name(L, {user, Id}) ->
    N = case lg_users:get(Id) of
            {ok, #lg_user{username = U}} -> U;
            _ -> Id
        end,
    case L of
        zh -> <<"用户 "/utf8, N/binary>>;
        en -> <<"user ", N/binary>>
    end.

scope_json({T, Id}) -> #{type => T, id => Id}.

period_name(zh, day) -> <<"日"/utf8>>;
period_name(zh, week) -> <<"周"/utf8>>;
period_name(zh, month) -> <<"月"/utf8>>;
period_name(en, day) -> <<"Today">>;
period_name(en, week) -> <<"This week">>;
period_name(en, month) -> <<"This month">>.

fmt_time(zh, null) -> <<"未知时间"/utf8>>;
fmt_time(en, null) -> <<"at an unknown time">>;
fmt_time(L, Ms) ->
    {{Y, Mo, D}, {H, Mi, _}} = calendar:system_time_to_local_time(Ms div 1000, second),
    T = iolist_to_binary(io_lib:format("~4..0b-~2..0b-~2..0b ~2..0b:~2..0b", [Y, Mo, D, H, Mi])),
    case L of
        zh -> T;
        en -> <<"at ", T/binary>>
    end.
