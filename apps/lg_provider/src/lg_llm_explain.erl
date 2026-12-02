%% @doc 上游报错解释（T37 / D10，参考 magpie 的 upstream_said.go / kept_error.go / netproxy/why.go）。
%%
%% 客户端收到的上游错误写成两行：
%%   upstream: <上游原话> (HTTP 403, code 1113, request id req_abc)
%%   litegate: <解释与建议>
%% 首行是上游原话（`lg_llm_error:classify/1` 取到的那句，原样），括号里只列原话里没出现的编号；只显示首行的客户端看到的
%% 仍是上游的话。第二行只在有解释时出现。网关自己产生的错误（网络、超时、非 API 响应）没有上游原话，写成
%% `litegate: <解释> (<原 message>)`。
%%
%% 运行参数：error_explain（缺省 true，false 时调用方走原来的 to_client/3）、error_show_credential（缺省 false：首行前缀写
%% `upstream`，不暴露凭证名）。解释语言跟请求的 Accept-Language（首选 zh* 为中文，其余与没带为英文），由 HTTP 处理进程
%% 用 put_lang/1 记在进程字典里：开流后的错误帧在 lg_provider_stream 里生成，拿不到请求头。
%%
%% 解释规则：E1 上下文超长（并改写成客户端协议认的类型 / 错误码，见 lg_llm_error:to_client/4）、E2–E10 按分类
%% （余额、额度、不提供、上游凭证、地域、限流、繁忙、太大、下线）、供应商错误码（GLM、MiniMax）、N1–N7 网络与超时、
%% E11 网页 / Cloudflare 验证页 / 空响应。措辞样本只用真实上游原文。
%% 回退全部失败时（ctx 带 attempts 且多于一个）在后面附上每个候选一句原因（D10 §6，最多 4 行）。
-module(lg_llm_explain).

-export([enabled/0, show_credential/0, lang/1, put_lang/1, current_lang/0]).
-export([message/2, notes/2, text/2, too_long/1, net_cause/2, page_cause/1, summary/2, client_type/2]).
-export([vendor_code/1, request_id/2]).
-export([stored/1, render_stored/2, log_info/2]).

-type lang() :: zh | en.
-type note() :: {atom() | tuple(), map()}.
%% attempts：回退全部失败时每个候选的 #{kind, message, name}（按尝试顺序），route：客户端请求的模型名
-type ctx() :: #{lang => lang(), name => binary(), host => binary(), upstream_model => binary(),
                 route => binary(), attempts => [map()]}.
-export_type([lang/0, note/0, ctx/0]).

-define(LANG_KEY, lg_explain_lang).
-define(MAX_SUMMARY, 4).
-define(MAX_WORDS, 80).

%%====================================================================
%% 开关与语言
%%====================================================================

-spec enabled() -> boolean().
enabled() ->
    lg_config:get(error_explain) =/= false.

-spec show_credential() -> boolean().
show_credential() ->
    lg_config:get(error_show_credential) =:= true.

%% @doc Accept-Language 的首选语言：zh* 为中文，其余（含没带）为英文。只看首选，不按 q 值排序。
-spec lang(binary() | undefined) -> lang().
lang(V) when is_binary(V) ->
    case string:lowercase(string:trim(V)) of
        <<"zh", _/binary>> -> zh;
        _ -> en
    end;
lang(_) ->
    en.

-spec put_lang(lang()) -> ok.
put_lang(L) when L =:= zh; L =:= en ->
    put(?LANG_KEY, L),
    ok.

-spec current_lang() -> lang().
current_lang() ->
    case get(?LANG_KEY) of
        zh -> zh;
        _ -> en
    end.

%%====================================================================
%% 消息
%%====================================================================

%% @doc 客户端看到的错误消息（D10 §3）。
-spec message(lg_llm_error:error(), ctx()) -> binary().
message(#{upstream := #{status := S, headers := H, body := B}, message := Words} = Err, Ctx) ->
    Lang = maps:get(lang, Ctx, en),
    case cascaded(Words) of
        true ->
            %% 上游也是 litegate（或同样格式的网关）：原话已是两行格式，不再叠加
            Words;
        false ->
            First = first_line(prefix(Ctx), Words, S, vendor_code(B), request_id(H, B)),
            Explained = case [text(N, Lang) || N <- notes(Err, Ctx)] of
                            [] -> First;
                            Notes -> <<First/binary, "\nlitegate: ", (join(Notes))/binary>>
                        end,
            with_summary(Explained, Ctx)
    end;
message(#{message := M} = Err, Ctx) ->
    Lang = maps:get(lang, Ctx, en),
    Explained = case [text(N, Lang) || N <- notes(Err, Ctx)] of
                    [] -> M;
                    Notes -> <<"litegate: ", (join(Notes))/binary, " (", M/binary, ")">>
                end,
    with_summary(Explained, Ctx).

with_summary(Msg, Ctx) ->
    case summary(Ctx, maps:get(lang, Ctx, en)) of
        <<>> -> Msg;
        Sum -> <<Msg/binary, $\n, Sum/binary>>
    end.

%% @doc 回退全部失败的汇总（D10 §6）：ctx 的 attempts 多于一个时，
%%   litegate: tried 3 upstreams of model `gpt`, none answered:
%%   - #1 plan quota used up: <原话前 80 字>
%% 最多 4 行，超出写「… and N more」；候选只写序号，error_show_credential 打开时写凭证名。
-spec summary(ctx(), lang()) -> binary().
summary(#{attempts := [_, _ | _] = As} = Ctx, Lang) ->
    N = length(As),
    Route = maps:get(route, Ctx, undefined),
    Head = case {Lang, Route} of
               {en, R} when is_binary(R) -> <<"litegate: tried ", (integer_to_binary(N))/binary, " upstreams of model `", R/binary, "`, none answered:">>;
               {en, _} -> <<"litegate: tried ", (integer_to_binary(N))/binary, " upstreams, none answered:">>;
               {zh, R} when is_binary(R) -> <<"litegate: 模型 `"/utf8, R/binary, "` 的 "/utf8, (integer_to_binary(N))/binary, " 个上游都没有成功："/utf8>>;
               {zh, _} -> <<"litegate: "/utf8, (integer_to_binary(N))/binary, " 个上游都没有成功："/utf8>>
           end,
    {Shown, Rest} = lists:split(min(N, ?MAX_SUMMARY), As),
    Lines = [attempt_line(I, A, Lang) || {I, A} <- lists:zip(lists:seq(1, length(Shown)), Shown)],
    More = case {length(Rest), Lang} of
               {0, _} -> [];
               {M, en} -> [<<"- … and ", (integer_to_binary(M))/binary, " more">>];
               {M, zh} -> [<<"- …… 另有 "/utf8, (integer_to_binary(M))/binary, " 个"/utf8>>]
           end,
    iolist_to_binary(lists:join($\n, [Head | Lines ++ More]));
summary(_, _) ->
    <<>>.

attempt_line(I, A, Lang) ->
    Who = case {maps:get(name, A, undefined), show_credential()} of
              {Name, true} when is_binary(Name) -> <<"#", (integer_to_binary(I))/binary, " ", Name/binary>>;
              _ -> <<"#", (integer_to_binary(I))/binary>>
          end,
    Words = clip(maps:get(message, A, <<>>)),
    Reason = kind_phrase(maps:get(kind, A, undefined), Lang),
    case Words of
        <<>> -> <<"- ", Who/binary, " ", Reason/binary>>;
        _ -> <<"- ", Who/binary, " ", Reason/binary, ": ", Words/binary>>
    end.

clip(M) when is_binary(M) ->
    case string:length(M) > ?MAX_WORDS of
        true -> <<(unicode:characters_to_binary(string:slice(M, 0, ?MAX_WORDS)))/binary, "…"/utf8>>;
        false -> M
    end;
clip(_) ->
    <<>>.

kind_phrase(credit, en) -> <<"out of balance">>;
kind_phrase(credit, zh) -> <<"余额不足"/utf8>>;
kind_phrase(quota, en) -> <<"plan quota used up">>;
kind_phrase(quota, zh) -> <<"套餐额度用完"/utf8>>;
kind_phrase(unserved, en) -> <<"doesn't serve this model">>;
kind_phrase(unserved, zh) -> <<"不提供这个模型"/utf8>>;
kind_phrase(auth, en) -> <<"credential rejected by the upstream">>;
kind_phrase(auth, zh) -> <<"上游凭证被拒"/utf8>>;
kind_phrase(rate_limit, en) -> <<"rate limited">>;
kind_phrase(rate_limit, zh) -> <<"被限流"/utf8>>;
kind_phrase(concurrency, en) -> <<"concurrency full">>;
kind_phrase(concurrency, zh) -> <<"并发已满"/utf8>>;
kind_phrase(server, en) -> <<"upstream error">>;
kind_phrase(server, zh) -> <<"上游出错"/utf8>>;
kind_phrase(timeout, en) -> <<"timed out">>;
kind_phrase(timeout, zh) -> <<"超时"/utf8>>;
kind_phrase(network, en) -> <<"network error">>;
kind_phrase(network, zh) -> <<"网络错误"/utf8>>;
kind_phrase(client, en) -> <<"request refused">>;
kind_phrase(client, zh) -> <<"请求被拒"/utf8>>;
kind_phrase(_, en) -> <<"failed">>;
kind_phrase(_, zh) -> <<"失败"/utf8>>.

%% @doc 客户端协议的错误类型：上游拒绝 litegate 保存的凭证（auth）回给客户端时是 api_error（同 502，D10 §9-1），
%% 其余按 lg_llm_error:type_of/2。
-spec client_type(openai | anthropic | responses, lg_llm_error:error()) -> binary().
client_type(_Format, #{kind := auth}) -> <<"api_error">>;
client_type(Format, Err) -> lg_llm_error:type_of(Format, Err).

prefix(#{name := Name}) when is_binary(Name), Name =/= <<>> ->
    case show_credential() of
        true -> Name;
        false -> <<"upstream">>
    end;
prefix(_) ->
    <<"upstream">>.

cascaded(Words) ->
    binary:match(Words, <<"\nlitegate: ">>) =/= nomatch
        orelse binary:match(Words, <<"upstream: ">>) =:= {0, 10}.

first_line(Prefix, Words, Status, Code, ReqId) ->
    Named = [P || {P, Show} <- [{<<"HTTP ", (integer_to_binary(Status))/binary>>,
                                 not has(Words, integer_to_binary(Status))},
                                {<<"code ", (bin(Code))/binary>>, Code =/= undefined andalso not has(Words, bin(Code))},
                                {<<"request id ", (bin(ReqId))/binary>>, ReqId =/= undefined andalso not has(Words, bin(ReqId))}],
                  Show],
    Line = <<Prefix/binary, ": ", Words/binary>>,
    case Named of
        [] -> Line;
        _ -> <<Line/binary, " (", (iolist_to_binary(lists:join(<<", ">>, Named)))/binary, ")">>
    end.

join(Notes) ->
    iolist_to_binary(lists:join(<<" — ">>, Notes)).

has(Words, Part) ->
    binary:match(Words, Part) =/= nomatch.

bin(undefined) -> <<>>;
bin(B) when is_binary(B) -> B;
bin(I) when is_integer(I) -> integer_to_binary(I).

%%====================================================================
%% 解释规则
%%====================================================================

%% @doc 一个错误的解释（可能多条），{Key, Args}。
-spec notes(lg_llm_error:error(), ctx()) -> [note()].
notes(#{cause := {network, Phase, R}}, Ctx) ->
    case net_cause(Phase, R) of
        undefined -> [];
        K -> [{K, #{host => host(Ctx)}}]
    end;
notes(#{cause := {timeout, P}}, _Ctx) ->
    [{{timeout, P}, #{}}];
notes(#{cause := {page, P}}, _Ctx) when P =/= other ->
    [{{page, P}, #{}}];
notes(#{upstream := #{}} = Err, Ctx) ->
    Model = maps:get(upstream_model, Ctx, undefined),
    first_note([fun() -> region(Err) end,
                fun() -> retired(Err, Model) end,
                fun() -> case too_long(Err) of true -> {too_long, #{model => Model}}; false -> undefined end end,
                fun() -> vendor(Err) end,
                fun() -> by_kind(Err, Model) end]);
notes(_, _) ->
    [].

first_note([]) -> [];
first_note([F | Rest]) ->
    case F() of
        undefined -> first_note(Rest);
        N -> [N]
    end.

text_of(#{message := M, upstream := #{body := B}}) ->
    lg_llm_error:normalize(<<M/binary, $\n, B/binary>>).

%% E6 地域：上游按出口地区拒绝（措辞来自 OpenAI / Anthropic / Gemini 原文）
region(#{status := S} = Err) when S >= 400, S < 500 ->
    T = text_of(Err),
    case lists:any(fun(W) -> binary:match(T, W) =/= nomatch end,
                   [<<"unsupported_country_region_territory">>, <<"country, region, or territory not supported">>,
                    <<"not available in your region">>, <<"user location is not supported">>]) of
        true -> {region, #{}};
        false -> undefined
    end;
region(_) ->
    undefined.

%% E10 下线：与 lg_router_attempt 剔除退役目标同一判断
retired(#{status := S, message := M}, Model) ->
    case lg_unfit:retired_error(S, M) of
        true -> {retired, #{model => Model}};
        false -> undefined
    end.

%% 供应商错误码（只放有真实原文的）：GLM Coding Plan 1308（5 小时窗口）、1310（周 / 月）、1113（余额）；
%% MiniMax 1008（余额）、2056（Token Plan 用量）。错误码在各家之间不重叠，按错误体里的码认，不要求凭证标了供应商。
vendor(#{kind := K, upstream := #{body := B}} = Err) ->
    T = lg_llm_error:normalize(B),
    Has = fun(Ws) -> lists:any(fun(W) -> binary:match(T, W) =/= nomatch end, Ws) end,
    Reset = maps:get(reset_at, Err, undefined),
    if K =:= quota ->
            case {Has([<<"\"code\":\"1308\"">>, <<"\"code\":1308">>]),
                  Has([<<"\"code\":\"1310\"">>, <<"\"code\":1310">>]),
                  Has([<<"\"status_code\":2056">>, <<"\"code\":2056">>, <<"(2056)">>])} of
                {true, _, _} -> {glm_window, #{reset_at => Reset}};
                {_, true, _} -> {glm_week, #{reset_at => Reset}};
                {_, _, true} -> {minimax_plan, #{reset_at => Reset}};
                _ -> undefined
            end;
       K =:= credit ->
            case {Has([<<"\"code\":\"1113\"">>, <<"\"code\":1113">>]), Has([<<"\"status_code\":1008">>])} of
                {true, _} -> {glm_credit, #{}};
                {_, true} -> {minimax_credit, #{}};
                _ -> undefined
            end;
       true -> undefined
    end.

by_kind(#{kind := credit}, _) -> {credit, #{}};
by_kind(#{kind := quota} = E, _) -> {quota, #{reset_at => maps:get(reset_at, E, undefined)}};
by_kind(#{kind := unserved}, Model) -> {unserved, #{model => Model}};
by_kind(#{kind := auth}, _) -> {auth, #{}};
by_kind(#{kind := rate_limit} = E, _) -> {rate_limit, #{retry_after_ms => maps:get(retry_after_ms, E, undefined)}};
by_kind(#{kind := server, status := S} = E, _) ->
    T = text_of(E),
    case S =:= 529 orelse lists:any(fun(W) -> binary:match(T, W) =/= nomatch end,
                                    [<<"overloaded">>, <<"server is busy">>, <<"负载"/utf8>>, <<"繁忙"/utf8>>]) of
        true -> {busy, #{}};
        false -> undefined
    end;
by_kind(#{status := 413}, _) -> {body_too_large, #{}};
by_kind(_, _) -> undefined.

host(#{host := H}) when is_binary(H), H =/= <<>> -> H;
host(_) -> undefined.

%% @doc E1：上游以 400 / 413 / 422 拒绝、原话说请求超出上下文窗口。
-spec too_long(lg_llm_error:error()) -> boolean().
too_long(#{status := S, upstream := #{body := B}, message := M}) when S =:= 400; S =:= 413; S =:= 422 ->
    Text = lg_llm_error:normalize(<<M/binary, $\n, B/binary>>),
    lists:any(fun(W) -> binary:match(Text, W) =/= nomatch end, too_long_words());
too_long(_) ->
    false.

%% 匹配对象已转小写（lg_llm_error:normalize/1，\u 转义已解码）
too_long_words() ->
    [<<"context_length_exceeded">>,                    %% OpenAI 错误码
     <<"maximum context length">>,                     %% OpenAI / DeepSeek / vLLM：This model's maximum context length is …
     <<"prompt is too long">>,                         %% Anthropic：prompt is too long: 210000 tokens > 200000 maximum
     <<"exceed context limit">>,                       %% Anthropic：input length and `max_tokens` exceed context limit
     <<"input token count">>,                          %% Gemini：The input token count (…) exceeds the maximum number of tokens allowed
     <<"range of input length">>,                      %% 百炼：Range of input length should be [1, 98304]
     <<"prompt exceeds max length">>,                  %% GLM 1261
     <<"exceeded model token limit">>,                 %% Moonshot：Your request exceeded model token limit
     <<"context window exceeds limit">>,               %% MiniMax 2013
     <<"reduce the length of the messages">>].         %% OpenAI 旧版措辞

%% @doc N1–N6：连接 / 请求失败的原因（gun / ssl 的错误 term，可能层层包着）→ 解释 Key。
-spec net_cause(connect | request, term()) -> atom() | undefined.
net_cause(Phase, R) ->
    case find_net(R) of
        timeout when Phase =:= connect -> connect_timeout;
        timeout -> undefined;
        K -> K
    end.

find_net(nxdomain) -> nxdomain;
find_net(econnrefused) -> econnrefused;
find_net(ehostunreach) -> unreachable;
find_net(enetunreach) -> unreachable;
find_net(no_cacerts) -> no_cacerts;
find_net(timeout) -> timeout;
find_net(etimedout) -> timeout;
find_net(closed) -> closed;
find_net({tls_alert, {Desc, _}}) -> tls_cause(Desc);
find_net({tls_alert, Desc}) when is_atom(Desc) -> tls_cause(Desc);
find_net(T) when is_tuple(T) -> first_net(tuple_to_list(T));
find_net(L) when is_list(L) -> first_net(L);
find_net(_) -> undefined.

first_net([]) -> undefined;
first_net([H | T]) ->
    case find_net(H) of
        undefined -> first_net(T);
        K -> K
    end.

%% 握手收到的不是 TLS 记录（对端是明文 HTTP）：unexpected_message / record_overflow / decode_error
tls_cause(D) when D =:= unexpected_message; D =:= record_overflow; D =:= decode_error -> not_tls;
tls_cause(D) when D =:= unknown_ca; D =:= bad_certificate; D =:= certificate_expired;
                  D =:= certificate_unknown; D =:= handshake_failure -> bad_cert;
tls_cause(_) -> undefined.

%% @doc E11：非 API 响应的页面类型。
-spec page_cause(binary()) -> empty | cloudflare | html | other.
page_cause(<<>>) ->
    empty;
page_cause(Body) ->
    Head = string:lowercase(binary:part(Body, 0, min(byte_size(Body), 8192))),
    case has(Head, <<"just a moment">>) orelse has(Head, <<"cf-chl">>) orelse has(Head, <<"cloudflare">>) of
        true -> cloudflare;
        false ->
            case has(Head, <<"<html">>) orelse has(Head, <<"<!doctype html">>) of
                true -> html;
                false -> other
            end
    end.

%%====================================================================
%% 请求日志（P3）
%%====================================================================

%% @doc 请求日志里的错误：解释按 {Key, Args} 存（stored/1，JSON 可直接编码），显示时按语言渲染（render_stored/2）；
%% 上游错误另记上游状态码、错误码与 request id，日志详情里与原话分开显示。
-spec log_info(lg_llm_error:error(), ctx()) -> map().
log_info(#{upstream := #{status := S, headers := H, body := B}} = Err, Ctx) ->
    maps:filter(fun(_, V) -> V =/= undefined andalso V =/= [] end,
                #{explain => stored(notes(Err, Ctx)), upstream_status => S,
                  code => vendor_code(B), request_id => request_id(H, B)});
log_info(Err, Ctx) ->
    case stored(notes(Err, Ctx)) of
        [] -> #{};
        X -> #{explain => X}
    end.

%% @doc 解释存成 #{key, args}：Key 为二进制（{timeout, idle} 写成 <<"timeout.idle">>），Args 只留已知字段、去掉 undefined。
-spec stored([note()]) -> [map()].
stored(Notes) ->
    [#{key => key_bin(K),
       args => maps:filter(fun(F, V) -> V =/= undefined andalso lists:member(F, arg_fields()) end, A)}
     || {K, A} <- Notes].

key_bin({A, B}) -> <<(atom_to_binary(A))/binary, $., (atom_to_binary(B))/binary>>;
key_bin(A) when is_atom(A) -> atom_to_binary(A).

arg_fields() ->
    [model, host, reset_at, retry_after_ms, route].

%% @doc 把日志里存的解释按语言渲染成句子；认不出的条目跳过（旧版本写的、或键已改名）。
-spec render_stored(term(), lang()) -> [binary()].
render_stored(List, Lang) when is_list(List) ->
    lists:flatmap(fun(X) ->
                          try [text(note_of(X), Lang)]
                          catch _:_ -> []
                          end
                  end, List);
render_stored(_, _) ->
    [].

note_of(#{key := K} = X) -> note_of(K, maps:get(args, X, #{}));
note_of(#{<<"key">> := K} = X) -> note_of(K, maps:get(<<"args">>, X, #{})).

note_of(K, Args) ->
    Key = case binary:split(K, <<".">>) of
              [A, B] -> {binary_to_existing_atom(A), binary_to_existing_atom(B)};
              [A] -> binary_to_existing_atom(A)
          end,
    {Key, maps:from_list([{F, V} || F <- arg_fields(),
                                    V <- [maps:get(F, Args, maps:get(atom_to_binary(F), Args, undefined))],
                                    V =/= undefined])}.

%%====================================================================
%% 编号
%%====================================================================

%% @doc 上游错误体里的错误码：error.code，其次顶层 code；没有或为 null 时 undefined。
-spec vendor_code(binary()) -> binary() | integer() | undefined.
vendor_code(Body) ->
    try json:decode(Body) of
        #{<<"error">> := #{<<"code">> := C}} when is_binary(C), C =/= <<>>; is_integer(C) -> C;
        #{<<"code">> := C} when is_binary(C), C =/= <<>>; is_integer(C) -> C;
        _ -> undefined
    catch
        _:_ -> undefined
    end.

%% @doc 上游的 request id：响应头 x-request-id / request-id，其次错误体顶层 request_id。
-spec request_id(list(), binary()) -> binary() | undefined.
request_id(Headers, Body) ->
    case [V || {K, V} <- Headers, is_binary(K), V =/= <<>>,
               lists:member(string:lowercase(K), [<<"x-request-id">>, <<"request-id">>])] of
        [V | _] -> V;
        [] ->
            try json:decode(Body) of
                #{<<"request_id">> := V} when is_binary(V), V =/= <<>> -> V;
                _ -> undefined
            catch
                _:_ -> undefined
            end
    end.

%%====================================================================
%% 文案（中英文各自成句，不逐段翻译拼接）
%%====================================================================

-spec text(note(), lang()) -> binary().
text({too_long, #{model := M}}, en) when is_binary(M) ->
    <<"the request is longer than the context window of ", M/binary, ": compact or shorten the conversation and retry">>;
text({too_long, _}, en) ->
    <<"the request is longer than the model's context window: compact or shorten the conversation and retry">>;
text({too_long, #{model := M}}, zh) when is_binary(M) ->
    <<"请求超出 "/utf8, M/binary, " 的上下文窗口：压缩或缩短对话后重试"/utf8>>;
text({too_long, _}, zh) ->
    <<"请求超出模型的上下文窗口：压缩或缩短对话后重试"/utf8>>;

text({nxdomain, A}, en) ->
    <<"cannot resolve ", (h(A, en))/binary, ": check the domain in the credential's base_url">>;
text({nxdomain, A}, zh) ->
    <<"解析不到 "/utf8, (h(A, zh))/binary, "：检查上游凭证 base_url 的域名"/utf8>>;
text({econnrefused, A}, en) ->
    <<(h(A, en))/binary, " refused the connection: the service is not running or the port is wrong">>;
text({econnrefused, A}, zh) ->
    <<(h(A, zh))/binary, " 拒绝连接：服务没开或端口不对"/utf8>>;
text({unreachable, A}, en) ->
    <<"no network route to ", (h(A, en))/binary>>;
text({unreachable, A}, zh) ->
    <<"网络不通 "/utf8, (h(A, zh))/binary>>;
text({connect_timeout, A}, en) ->
    <<"connecting to ", (h(A, en))/binary, " timed out (upstream_connect_timeout_ms)">>;
text({connect_timeout, A}, zh) ->
    <<"连接 "/utf8, (h(A, zh))/binary, " 超时（upstream_connect_timeout_ms）"/utf8>>;
text({bad_cert, A}, en) ->
    <<"the TLS certificate of ", (h(A, en))/binary, " is not trusted (self-signed, expired or for another host name)">>;
text({bad_cert, A}, zh) ->
    <<(h(A, zh))/binary, " 的 TLS 证书不受信任（自签、过期或域名不符）"/utf8>>;
text({no_cacerts, _}, en) ->
    <<"this machine has no CA certificates to verify TLS: install the system CA bundle">>;
text({no_cacerts, _}, zh) ->
    <<"本机没有 CA 证书，无法校验 TLS：请安装系统 CA 证书包"/utf8>>;
text({not_tls, A}, en) ->
    <<(h(A, en))/binary, " does not speak TLS: use http:// instead of https:// in the credential's base_url">>;
text({not_tls, A}, zh) ->
    <<(h(A, zh))/binary, " 不讲 TLS：把上游凭证的 base_url 改成 http://"/utf8>>;
text({closed, _}, en) ->
    <<"the upstream closed the connection before replying: often a wrong protocol in base_url, or a proxy cutting the connection">>;
text({closed, _}, zh) ->
    <<"上游没回复就断开了连接：常见于 base_url 的协议不对，或被代理 / 中间设备掐断"/utf8>>;

text({{timeout, first_byte}, _}, en) ->
    <<"the upstream sent response headers but no data after them: it may be overloaded; retry later">>;
text({{timeout, first_byte}, _}, zh) ->
    <<"上游回了响应头之后没有数据：可能过载，稍后重试"/utf8>>;
text({{timeout, idle}, _}, en) ->
    <<"the stream went silent longer than stream_idle_timeout_ms: raise it for models that think for a long time">>;
text({{timeout, idle}, _}, zh) ->
    <<"流式输出停顿超过 stream_idle_timeout_ms：长时间思考的模型可调大这个参数"/utf8>>;
text({{timeout, total}, _}, en) ->
    <<"the reply took longer than stream_max_ms: raise it or ask for shorter output">>;
text({{timeout, total}, _}, zh) ->
    <<"回复总时长超过 stream_max_ms：调大这个参数或减少输出"/utf8>>;
text({{timeout, response}, _}, en) ->
    <<"the upstream did not answer within upstream_timeout_ms: it may be overloaded; retry later">>;
text({{timeout, response}, _}, zh) ->
    <<"上游在 upstream_timeout_ms 内没有回复：可能过载，稍后重试"/utf8>>;

text({{page, html}, _}, en) ->
    <<"the upstream returned a web page instead of an API response: the credential's base_url is probably wrong (missing /v1?)">>;
text({{page, html}, _}, zh) ->
    <<"上游回了网页而不是 API 响应：多半是上游凭证的 base_url 不对（少了 /v1？）"/utf8>>;
text({{page, cloudflare}, _}, en) ->
    <<"the upstream returned a Cloudflare challenge page: the request was blocked before it reached the API">>;
text({{page, cloudflare}, _}, zh) ->
    <<"上游回了 Cloudflare 验证页：请求在到达 API 之前被拦下"/utf8>>;
text({{page, empty}, _}, en) ->
    <<"the upstream returned an empty response: check the credential's base_url">>;
text({{page, empty}, _}, zh) ->
    <<"上游回了空响应：检查上游凭证的 base_url"/utf8>>;

text({credit, _}, en) ->
    <<"the upstream account is out of balance and works again once topped up; this is not about your API key">>;
text({credit, _}, zh) ->
    <<"上游账户余额不足，充值后恢复；与你的 API Key 无关"/utf8>>;
text({quota, A}, en) ->
    <<"the upstream plan's quota is used up", (resets(A, en))/binary, "; this is not about your API key">>;
text({quota, A}, zh) ->
    <<"上游套餐额度用完"/utf8, (resets(A, zh))/binary, "；与你的 API Key 无关"/utf8>>;
text({unserved, #{model := M}}, en) when is_binary(M) ->
    <<"this upstream's plan doesn't serve ", M/binary, ": not about your API key or the request; other upstreams of the model may still answer">>;
text({unserved, _}, en) ->
    <<"this upstream's plan doesn't serve the model: not about your API key or the request; other upstreams of the model may still answer">>;
text({unserved, #{model := M}}, zh) when is_binary(M) ->
    <<"该上游的套餐不提供 "/utf8, M/binary, "：与你的 API Key 和请求内容无关，这个模型的其他上游可能仍可用"/utf8>>;
text({unserved, _}, zh) ->
    <<"该上游的套餐不提供这个模型：与你的 API Key 和请求内容无关，这个模型的其他上游可能仍可用"/utf8>>;
text({auth, _}, en) ->
    <<"the upstream rejected the credential litegate holds for it, not your API key: an administrator should check this route's credential in the console">>;
text({auth, _}, zh) ->
    <<"上游拒绝的是 litegate 保存的上游凭证，不是你的 API Key：请管理员在控制台检查这条路由的凭证"/utf8>>;
text({region, _}, en) ->
    <<"the upstream refuses requests from the region litegate connects from: the restriction is on the model and region, not the account; use another upstream or another egress region">>;
text({region, _}, zh) ->
    <<"上游按出口地区拒绝：限制在模型与地区上，不在账号上；换一个上游或换出口地区"/utf8>>;
text({rate_limit, #{retry_after_ms := Ms}}, en) when is_integer(Ms) ->
    <<"the upstream is rate limiting: retry in ", (secs(Ms))/binary, " s">>;
text({rate_limit, _}, en) ->
    <<"the upstream is rate limiting: retry later">>;
text({rate_limit, #{retry_after_ms := Ms}}, zh) when is_integer(Ms) ->
    <<"上游限流："/utf8, (secs(Ms))/binary, " 秒后重试"/utf8>>;
text({rate_limit, _}, zh) ->
    <<"上游限流：稍后重试"/utf8>>;
text({busy, _}, en) ->
    <<"the upstream is busy, not out of quota: retry later">>;
text({busy, _}, zh) ->
    <<"上游繁忙，不是额度问题：稍后重试"/utf8>>;
text({body_too_large, _}, en) ->
    <<"the request body is larger than the upstream accepts: send fewer or smaller images / attachments">>;
text({body_too_large, _}, zh) ->
    <<"请求体超过上游的上限：减少图片 / 附件或换小一些的"/utf8>>;
text({retired, #{model := M}}, en) when is_binary(M) ->
    <<"the upstream says ", M/binary, " has been retired: litegate stops trying this upstream for the model for a week">>;
text({retired, _}, en) ->
    <<"the upstream says the model has been retired: litegate stops trying this upstream for the model for a week">>;
text({retired, #{model := M}}, zh) when is_binary(M) ->
    <<"上游宣告 "/utf8, M/binary, " 已下线：litegate 一周内不再向这个上游请求该模型"/utf8>>;
text({retired, _}, zh) ->
    <<"上游宣告该模型已下线：litegate 一周内不再向这个上游请求该模型"/utf8>>;
text({glm_window, A}, en) ->
    <<"the GLM Coding Plan's 5-hour window is used up", (resets(A, en))/binary>>;
text({glm_window, A}, zh) ->
    <<"GLM Coding Plan 的 5 小时用量用完"/utf8, (resets(A, zh))/binary>>;
text({glm_week, A}, en) ->
    <<"the GLM Coding Plan's weekly / monthly limit is used up", (resets(A, en))/binary>>;
text({glm_week, A}, zh) ->
    <<"GLM Coding Plan 的周 / 月用量用完"/utf8, (resets(A, zh))/binary>>;
text({minimax_plan, A}, en) ->
    <<"the MiniMax Token Plan's usage is used up", (resets(A, en))/binary>>;
text({minimax_plan, A}, zh) ->
    <<"MiniMax Token Plan 的用量用完"/utf8, (resets(A, zh))/binary>>;
text({glm_credit, _}, en) ->
    <<"the GLM account is out of balance or has no resource package: top it up">>;
text({glm_credit, _}, zh) ->
    <<"GLM 账户余额不足或没有可用资源包：充值后恢复"/utf8>>;
text({minimax_credit, _}, en) ->
    <<"the MiniMax account is out of balance: top it up">>;
text({minimax_credit, _}, zh) ->
    <<"MiniMax 账户余额不足：充值后恢复"/utf8>>;
text({no_target, #{route := R}}, en) when is_binary(R) ->
    <<"every upstream of model `", R/binary, "` is disabled or retired by its upstream: an administrator should check the route">>;
text({no_target, _}, en) ->
    <<"every upstream of the model is disabled or retired by its upstream: an administrator should check the route">>;
text({no_target, #{route := R}}, zh) when is_binary(R) ->
    <<"模型 `"/utf8, R/binary, "` 的上游都已禁用或被上游宣告下线：请管理员检查这条路由"/utf8>>;
text({no_target, _}, zh) ->
    <<"这个模型的上游都已禁用或被上游宣告下线：请管理员检查这条路由"/utf8>>.

secs(Ms) ->
    integer_to_binary(max(1, (Ms + 999) div 1000)).

%% 重置时刻按运行参数 timezone_offset_min（缺省 UTC+8）写成本地时间
resets(#{reset_at := T}, Lang) when is_integer(T) ->
    Off = case catch lg_config:get(timezone_offset_min) of
              O when is_integer(O) -> O;
              _ -> 480
          end,
    {{Y, Mo, D}, {H, Mi, _}} = calendar:gregorian_seconds_to_datetime(T div 1000 + 62167219200 + Off * 60),
    Zone = iolist_to_binary(["UTC", case Off >= 0 of true -> "+"; false -> "-" end,
                             integer_to_list(abs(Off) div 60),
                             case abs(Off) rem 60 of 0 -> ""; R -> io_lib:format(":~2..0b", [R]) end]),
    When = iolist_to_binary(io_lib:format("~4..0b-~2..0b-~2..0b ~2..0b:~2..0b ~ts", [Y, Mo, D, H, Mi, Zone])),
    case Lang of
        en -> <<", resets around ", When/binary>>;
        zh -> <<"，约 "/utf8, When/binary, " 重置"/utf8>>
    end;
resets(_, _) ->
    <<>>.

h(#{host := H}, _) when is_binary(H) -> H;
h(_, en) -> <<"the upstream">>;
h(_, zh) -> <<"上游"/utf8>>.
