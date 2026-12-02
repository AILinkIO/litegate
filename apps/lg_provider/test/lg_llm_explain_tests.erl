-module(lg_llm_explain_tests).

%% T37 P1：上游报错解释（D10 §3–§5）。错误体样本取自真实上游原文。

-include_lib("eunit/include/eunit.hrl").

http(Status, Body) ->
    http(Status, [], Body).
http(Status, Headers, Body) ->
    lg_llm_error:classify({http_error, Status, Headers, iolist_to_binary(Body)}).

dec(IoData) ->
    json:decode(iolist_to_binary(IoData)).

with_env(Key, Value, Fun) ->
    application:set_env(lg_core, Key, Value),
    try Fun() after application:unset_env(lg_core, Key) end.

lang_test() ->
    ?assertEqual(zh, lg_llm_explain:lang(<<"zh-CN,zh;q=0.9,en;q=0.8">>)),
    ?assertEqual(zh, lg_llm_explain:lang(<<" ZH">>)),
    ?assertEqual(en, lg_llm_explain:lang(<<"en-US">>)),
    ?assertEqual(en, lg_llm_explain:lang(<<"ja">>)),
    ?assertEqual(en, lg_llm_explain:lang(undefined)),
    erase(lg_explain_lang),
    ?assertEqual(en, lg_llm_explain:current_lang()),
    ok = lg_llm_explain:put_lang(zh),
    ?assertEqual(zh, lg_llm_explain:current_lang()),
    erase(lg_explain_lang).

%% 首行：前缀 + 原话 + 原话里没有的编号；没有解释时只有一行
first_line_test() ->
    E = http(400, [{<<"x-request-id">>, <<"req_abc">>}],
             <<"{\"error\":{\"message\":\"bad param\",\"type\":\"invalid_request_error\",\"code\":\"invalid_value\"}}">>),
    ?assertEqual(<<"upstream: bad param (HTTP 400, code invalid_value, request id req_abc)">>,
                 lg_llm_explain:message(E, #{lang => en})),
    %% 原话已经说了状态码、错误码：不再重复
    E2 = http(400, <<"{\"error\":{\"code\":\"bad_x\",\"message\":\"code bad_x: HTTP 400 nope\"}}">>),
    ?assertEqual(<<"upstream: code bad_x: HTTP 400 nope">>, lg_llm_explain:message(E2, #{lang => en})),
    %% 整数错误码、错误体里的 request_id
    E3 = http(500, <<"{\"error\":{\"code\":1234,\"message\":\"boom\"},\"request_id\":\"r-9\"}">>),
    ?assertEqual(<<"upstream: boom (HTTP 500, code 1234, request id r-9)">>, lg_llm_explain:message(E3, #{lang => en})).

credential_name_test() ->
    E = http(400, <<"{\"error\":{\"message\":\"bad\"}}">>),
    Ctx = #{lang => en, name => <<"my-relay">>},
    ?assertEqual(<<"upstream: bad (HTTP 400)">>, lg_llm_explain:message(E, Ctx)),
    with_env(error_show_credential, true, fun() ->
        ?assertEqual(<<"my-relay: bad (HTTP 400)">>, lg_llm_explain:message(E, Ctx))
    end).

%% 上游也是 litegate：原话已是两行格式，不叠加
cascade_test() ->
    Inner = <<"upstream: prompt is too long: 210000 tokens > 200000 maximum (HTTP 400)\nlitegate: x">>,
    E = http(400, json:encode(#{<<"error">> => #{<<"message">> => Inner}})),
    ?assertEqual(Inner, lg_llm_explain:message(E, #{lang => en})).

too_long_test() ->
    Samples = [
        %% OpenAI
        {400, <<"{\"error\":{\"message\":\"This model's maximum context length is 128000 tokens. However, your messages resulted in 130532 tokens. Please reduce the length of the messages.\",\"type\":\"invalid_request_error\",\"param\":\"messages\",\"code\":\"context_length_exceeded\"}}">>},
        %% Anthropic
        {400, <<"{\"type\":\"error\",\"error\":{\"type\":\"invalid_request_error\",\"message\":\"prompt is too long: 210000 tokens > 200000 maximum\"}}">>},
        {400, <<"{\"type\":\"error\",\"error\":{\"type\":\"invalid_request_error\",\"message\":\"input length and `max_tokens` exceed context limit: 180000 + 64000 > 200000, decrease input length or `max_tokens` and try again\"}}">>},
        %% Gemini（OpenAI 兼容端点）
        {400, <<"{\"error\":{\"code\":400,\"message\":\"The input token count (1200000) exceeds the maximum number of tokens allowed (1048576).\",\"status\":\"INVALID_ARGUMENT\"}}">>},
        %% 百炼
        {400, <<"{\"error\":{\"message\":\"Range of input length should be [1, 98304]\",\"type\":\"invalid_request_error\",\"code\":\"invalid_parameter_error\"}}">>},
        %% Moonshot
        {400, <<"{\"error\":{\"message\":\"Invalid request: Your request exceeded model token limit: 131072\",\"type\":\"invalid_request_error\"}}">>},
        %% 413 / 422 同样认
        {413, <<"{\"error\":{\"message\":\"prompt is too long\"}}">>},
        {422, <<"{\"error\":{\"message\":\"maximum context length exceeded\"}}">>}],
    [?assert(lg_llm_explain:too_long(http(S, B))) || {S, B} <- Samples],
    %% 输出上限、限流里的 token 措辞、其他状态码不算
    ?assertNot(lg_llm_explain:too_long(http(400, <<"{\"error\":{\"message\":\"max_tokens: 100000 > 64000, which is the maximum allowed number of output tokens\"}}">>))),
    ?assertNot(lg_llm_explain:too_long(http(429, <<"{\"error\":{\"message\":\"too many tokens per minute, maximum context length\"}}">>))),
    ?assertNot(lg_llm_explain:too_long(http(500, <<"prompt is too long">>))),
    ?assertNot(lg_llm_explain:too_long(lg_llm_error:classify(timeout))).

too_long_message_test() ->
    E = http(400, <<"{\"error\":{\"message\":\"This model's maximum context length is 128000 tokens.\",\"code\":\"context_length_exceeded\"}}">>),
    ?assertEqual(<<"upstream: This model's maximum context length is 128000 tokens. (HTTP 400, code context_length_exceeded)\n"
                   "litegate: the request is longer than the context window of gpt-4o: compact or shorten the conversation and retry">>,
                 lg_llm_explain:message(E, #{lang => en, upstream_model => <<"gpt-4o">>})),
    Zh = lg_llm_explain:message(E, #{lang => zh}),
    ?assertMatch({_, _}, binary:match(Zh, <<"\nlitegate: 请求超出模型的上下文窗口"/utf8>>)).

%% 同协议透传：只改 message，其余字段原样；超长另改 type / code 与状态码
same_protocol_keep_test() ->
    Body = #{<<"error">> => #{<<"message">> => <<"bad param">>, <<"type">> => <<"invalid_request_error">>,
                              <<"param">> => <<"temperature">>, <<"code">> => null, <<"extra">> => 1}},
    E = http(400, json:encode(Body)),
    {400, Out} = lg_llm_error:to_client(openai, true, E, #{lang => en}),
    #{<<"error">> := Got} = dec(Out),
    ?assertEqual(maps:remove(<<"message">>, maps:get(<<"error">>, Body)), maps:remove(<<"message">>, Got)),
    ?assertEqual(<<"upstream: bad param (HTTP 400)">>, maps:get(<<"message">>, Got)),
    %% Anthropic 同协议、413 超长 → 400
    A = http(413, json:encode(#{<<"type">> => <<"error">>, <<"error">> => #{<<"type">> => <<"request_too_large">>,
                                                                          <<"message">> => <<"prompt is too long: 300000 tokens > 200000 maximum">>}})),
    {400, AOut} = lg_llm_error:to_client(anthropic, true, A, #{lang => en}),
    ?assertMatch(#{<<"type">> := <<"error">>,
                   <<"error">> := #{<<"type">> := <<"invalid_request_error">>,
                                    <<"message">> := <<"upstream: prompt is too long", _/binary>>}}, dec(AOut)).

%% 跨协议超长：OpenAI / Responses 带 context_length_exceeded；Anthropic message 带 prompt is too long
cross_protocol_too_long_test() ->
    E = http(400, <<"{\"error\":{\"message\":\"Range of input length should be [1, 98304]\"}}">>),
    {400, O} = lg_llm_error:to_client(openai, false, E, #{lang => en}),
    ?assertMatch(#{<<"error">> := #{<<"type">> := <<"invalid_request_error">>, <<"code">> := <<"context_length_exceeded">>}}, dec(O)),
    {400, R} = lg_llm_error:to_client(responses, false, E, #{lang => en}),
    ?assertMatch(#{<<"error">> := #{<<"code">> := <<"context_length_exceeded">>}}, dec(R)),
    {400, A} = lg_llm_error:to_client(anthropic, false, E, #{lang => en}),
    ?assertMatch(#{<<"error">> := #{<<"type">> := <<"invalid_request_error">>,
                                    <<"message">> := <<"prompt is too long: upstream: Range of input length", _/binary>>}}, dec(A)).

%% error_explain 关闭：与 to_client/3 逐字节相同
disabled_test() ->
    with_env(error_explain, false, fun() ->
        Cases = [{openai, true, http(400, <<"{\"error\":{\"message\":\"prompt is too long\"}}">>)},
                 {anthropic, false, http(429, <<"{\"error\":{\"message\":\"slow down\"}}">>)},
                 {openai, false, lg_llm_error:classify({connect_failed, {shutdown, nxdomain}})}],
        [?assertEqual(lg_llm_error:to_client(F, S, E), lg_llm_error:to_client(F, S, E, #{lang => zh})) || {F, S, E} <- Cases]
    end).

net_test() ->
    C = fun(R) -> lg_llm_error:classify({connect_failed, R}) end,
    Ctx = #{lang => en, host => <<"api.example.com:443">>},
    ?assertEqual(nxdomain, lg_llm_explain:net_cause(connect, {shutdown, nxdomain})),
    ?assertEqual(econnrefused, lg_llm_explain:net_cause(connect, {down, {shutdown, econnrefused}})),
    ?assertEqual(unreachable, lg_llm_explain:net_cause(connect, ehostunreach)),
    ?assertEqual(connect_timeout, lg_llm_explain:net_cause(connect, timeout)),
    ?assertEqual(undefined, lg_llm_explain:net_cause(request, timeout)),
    ?assertEqual(bad_cert, lg_llm_explain:net_cause(connect, {shutdown, {tls_alert, {unknown_ca, "TLS client: received CA unknown"}}})),
    ?assertEqual(not_tls, lg_llm_explain:net_cause(connect, {shutdown, {tls_alert, {unexpected_message, "x"}}})),
    ?assertEqual(no_cacerts, lg_llm_explain:net_cause(connect, no_cacerts)),
    ?assertEqual(closed, lg_llm_explain:net_cause(request, {stream_error, closed})),
    ?assertEqual(undefined, lg_llm_explain:net_cause(request, {weird, thing})),
    ?assertEqual(<<"litegate: cannot resolve api.example.com:443: check the domain in the credential's base_url "
                   "(Upstream connection failed: {shutdown,nxdomain})">>,
                 lg_llm_explain:message(C({shutdown, nxdomain}), Ctx)),
    Zh = lg_llm_explain:message(C(econnrefused), Ctx#{lang => zh}),
    ?assertMatch(<<"litegate: api.example.com:443 拒绝连接"/utf8, _/binary>>, Zh),
    %% 没有主机时说「上游」
    ?assertMatch(<<"litegate: the upstream does not speak TLS", _/binary>>,
                 lg_llm_explain:message(C({tls_alert, {record_overflow, "x"}}), #{lang => en})),
    %% 认不出的原因：原 message 不变
    Weird = C({weird, thing}),
    ?assertEqual(maps:get(message, Weird), lg_llm_explain:message(Weird, Ctx)).

timeout_test() ->
    ?assertMatch(<<"litegate: the stream went silent longer than stream_idle_timeout_ms", _/binary>>,
                 lg_llm_explain:message(lg_llm_error:classify({timeout, idle}), #{lang => en})),
    ?assertMatch(<<"litegate: 上游在 upstream_timeout_ms 内没有回复"/utf8, _/binary>>,
                 lg_llm_explain:message(lg_llm_error:classify(timeout), #{lang => zh})).

page_test() ->
    ?assertEqual(empty, lg_llm_explain:page_cause(<<>>)),
    ?assertEqual(cloudflare, lg_llm_explain:page_cause(<<"<!DOCTYPE html><html><head><title>Just a moment...</title>">>)),
    ?assertEqual(html, lg_llm_explain:page_cause(<<"<!doctype html><html><body>Welcome to nginx!</body></html>">>)),
    ?assertEqual(other, lg_llm_explain:page_cause(<<"plain text">>)),
    P = lg_llm_error:classify({not_api_reply, <<"<html><body>Welcome to nginx!</body></html>">>}),
    ?assertMatch(<<"litegate: the upstream returned a web page instead of an API response", _/binary>>,
                 lg_llm_explain:message(P, #{lang => en})),
    %% 认不出的页面：原 message 不变
    O = lg_llm_error:classify({not_api_reply, <<"plain text">>}),
    ?assertEqual(maps:get(message, O), lg_llm_explain:message(O, #{lang => en})).

%%====================================================================
%% P2：其余分类、供应商错误码、上游凭证 502、失败汇总
%%====================================================================

second_line(E, Ctx) ->
    M = lg_llm_explain:message(E, Ctx),
    case binary:split(M, <<"\nlitegate: ">>) of
        [_, L] -> hd(binary:split(L, <<"\n">>));
        _ -> none
    end.

kinds_test() ->
    En = #{lang => en, upstream_model => <<"glm-5">>},
    ?assertMatch(<<"the upstream account is out of balance", _/binary>>,
                 second_line(http(402, <<"{\"error\":{\"message\":\"Insufficient credits\"}}">>), En)),
    ?assertMatch(<<"this upstream's plan doesn't serve glm-5", _/binary>>,
                 second_line(http(403, <<"{\"error\":{\"message\":\"model is not available in the current token plan\"}}">>), En)),
    ?assertMatch(<<"the upstream rejected the credential litegate holds", _/binary>>,
                 second_line(http(401, <<"{\"error\":{\"message\":\"invalid api key\"}}">>), En)),
    ?assertEqual(<<"the upstream is rate limiting: retry in 3 s">>,
                 second_line(http(429, [{<<"retry-after">>, <<"3">>}], <<"{\"error\":{\"message\":\"slow down\"}}">>), En)),
    ?assertMatch(<<"the upstream is busy, not out of quota", _/binary>>,
                 second_line(http(500, <<"{\"error\":{\"message\":\"当前模型 gpt-5.5 负载已经达到上限，请稍后重试\"}}"/utf8>>), En)),
    ?assertMatch(<<"the upstream is busy", _/binary>>,
                 second_line(http(529, <<"{\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"Overloaded\"}}">>), En)),
    %% 普通 500 没有解释
    ?assertEqual(none, second_line(http(500, <<"{\"error\":{\"message\":\"internal\"}}">>), En)),
    ?assertMatch(<<"the request body is larger than the upstream accepts", _/binary>>,
                 second_line(http(413, <<"{\"error\":{\"message\":\"Request Entity Too Large\"}}">>), En)),
    ?assertMatch(<<"the upstream refuses requests from the region", _/binary>>,
                 second_line(http(403, <<"{\"error\":{\"code\":\"unsupported_country_region_territory\",\"message\":\"Country, region, or territory not supported\"}}">>), En)),
    ?assertMatch(<<"the upstream says glm-5 has been retired", _/binary>>,
                 second_line(http(404, <<"{\"error\":{\"message\":\"The model glm-5 has been deprecated\"}}">>), En)),
    %% 中文
    ?assertMatch(<<"上游拒绝的是 litegate 保存的上游凭证"/utf8, _/binary>>,
                 second_line(http(401, <<"{\"error\":{\"message\":\"invalid api key\"}}">>), #{lang => zh})).

quota_reset_test() ->
    %% 额度错误带重置时刻：按 timezone_offset_min（缺省 UTC+8）写本地时间
    E = (http(429, <<"{\"error\":{\"message\":\"usage limit reached\"}}">>))#{reset_at => 1798761600000},  %% 2027-01-01 08:00 UTC+8
    ?assertEqual(<<"the upstream plan's quota is used up, resets around 2027-01-01 08:00 UTC+8; this is not about your API key">>,
                 second_line(E, #{lang => en})),
    ?assertEqual(<<"上游套餐额度用完，约 2027-01-01 08:00 UTC+8 重置；与你的 API Key 无关"/utf8>>,
                 second_line(E, #{lang => zh})).

vendor_test() ->
    G = http(429, <<"{\"error\":{\"code\":\"1308\",\"message\":\"已达到 5 小时的使用上限。您的限额将在 2026-10-13 20:16:02 重置。\"}}"/utf8>>),
    ?assertMatch(<<"the GLM Coding Plan's 5-hour window is used up", _/binary>>, second_line(G, #{lang => en})),
    ?assertMatch(<<"the GLM Coding Plan's weekly / monthly limit", _/binary>>,
                 second_line(http(429, <<"{\"error\": {\"code\": 1310, \"message\": \"weekly\"}}">>), #{lang => en})),
    ?assertMatch(<<"the MiniMax Token Plan's usage is used up", _/binary>>,
                 second_line(http(429, <<"{\"type\":\"error\",\"error\":{\"type\":\"rate_limit_error\",\"message\":\"usage limit exceeded (2056)\"}}">>), #{lang => en})),
    ?assertMatch(<<"GLM 账户余额不足"/utf8, _/binary>>,
                 second_line(http(429, <<"{\"error\":{\"code\":\"1113\",\"message\":\"余额不足或无可用资源包,请充值。\"}}"/utf8>>), #{lang => zh})),
    ?assertMatch(<<"the MiniMax account is out of balance", _/binary>>,
                 second_line(http(400, <<"{\"base_resp\": {\"status_code\": 1008, \"status_msg\": \"insufficient balance\"}}">>), #{lang => en})).

%% 上游凭证被拒：502 + api_error，同协议也不透传；error_explain 关闭时保持原样
auth_502_test() ->
    E = http(401, <<"{\"error\":{\"message\":\"invalid api key\",\"type\":\"authentication_error\"}}">>),
    {502, O} = lg_llm_error:to_client(openai, true, E, #{lang => en}),
    ?assertMatch(#{<<"error">> := #{<<"type">> := <<"api_error">>, <<"message">> := <<"upstream: invalid api key (HTTP 401)\nlitegate: ", _/binary>>}}, dec(O)),
    {502, A} = lg_llm_error:to_client(anthropic, false, http(403, <<"{\"error\":{\"message\":\"forbidden\"}}">>), #{lang => en}),
    ?assertMatch(#{<<"error">> := #{<<"type">> := <<"api_error">>}}, dec(A)),
    ?assertEqual(<<"api_error">>, lg_llm_explain:client_type(anthropic, E)),
    with_env(error_explain, false, fun() ->
        ?assertMatch({401, _}, lg_llm_error:to_client(openai, true, E, #{lang => en}))
    end).

summary_test() ->
    Last = http(429, <<"{\"error\":{\"message\":\"slow down\"}}">>),
    As = [#{kind => quota, message => <<"usage limit reached">>, name => <<"relay-a">>},
          #{kind => auth, message => <<"invalid api key">>, name => <<"relay-b">>},
          #{kind => rate_limit, message => <<"slow down">>, name => <<"relay-c">>}],
    M = lg_llm_explain:message(Last, #{lang => en, route => <<"gpt">>, attempts => As}),
    ?assertEqual(<<"upstream: slow down (HTTP 429)\n"
                   "litegate: the upstream is rate limiting: retry later\n"
                   "litegate: tried 3 upstreams of model `gpt`, none answered:\n"
                   "- #1 plan quota used up: usage limit reached\n"
                   "- #2 credential rejected by the upstream: invalid api key\n"
                   "- #3 rate limited: slow down">>, M),
    %% 凭证名开关、超过 4 个、长原话截断
    Long = binary:copy(<<"x">>, 100),
    Many = [#{kind => server, message => Long, name => <<"r", (integer_to_binary(I))/binary>>} || I <- lists:seq(1, 6)],
    S = with_env(error_show_credential, true, fun() -> lg_llm_explain:summary(#{attempts => Many}, zh) end),
    Lines = binary:split(S, <<"\n">>, [global]),
    ?assertEqual(6, length(Lines)),
    ?assertEqual(<<"litegate: 6 个上游都没有成功："/utf8>>, hd(Lines)),
    ?assertMatch(<<"- #1 r1 上游出错: "/utf8, _/binary>>, lists:nth(2, Lines)),
    ?assertMatch({_, _}, binary:match(lists:nth(2, Lines), <<"…"/utf8>>)),
    ?assertEqual(<<"- …… 另有 2 个"/utf8>>, lists:last(Lines)),
    %% 只有一个候选：不汇总
    ?assertEqual(<<>>, lg_llm_explain:summary(#{attempts => [hd(As)]}, en)).

%%====================================================================
%% P3：日志里存 {Key, Args}，显示时按语言渲染
%%====================================================================

stored_test() ->
    E = http(400, [{<<"x-request-id">>, <<"req_1">>}],
             <<"{\"error\":{\"message\":\"prompt is too long: 210000 tokens > 200000 maximum\",\"code\":\"too_long\"}}">>),
    Info = lg_llm_explain:log_info(E, #{upstream_model => <<"claude-x">>, host => <<"h:443">>}),
    ?assertEqual(#{explain => [#{key => <<"too_long">>, args => #{model => <<"claude-x">>}}],
                   upstream_status => 400, code => <<"too_long">>, request_id => <<"req_1">>}, Info),
    #{explain := X} = Info,
    ?assertEqual([<<"the request is longer than the context window of claude-x: compact or shorten the conversation and retry">>],
                 lg_llm_explain:render_stored(X, en)),
    %% JSON 往返后（键为二进制）也能渲染；元组键写成 a.b
    T = lg_llm_explain:log_info(lg_llm_error:classify({timeout, idle}), #{}),
    ?assertEqual(#{explain => [#{key => <<"timeout.idle">>, args => #{}}]}, T),
    Json = json:decode(iolist_to_binary(json:encode(maps:get(explain, Info)))),
    ?assertMatch([<<"请求超出 claude-x 的上下文窗口"/utf8, _/binary>>], lg_llm_explain:render_stored(Json, zh)),
    %% 认不出的条目跳过；没有解释时不记 explain
    ?assertEqual([], lg_llm_explain:render_stored([#{key => <<"no_such_note_xyz">>, args => #{}}, junk], en)),
    ?assertEqual([], lg_llm_explain:render_stored(undefined, en)),
    ?assertEqual(#{upstream_status => 500}, lg_llm_explain:log_info(http(500, <<"x">>), #{})).
