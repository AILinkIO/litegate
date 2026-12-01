%% @doc 本地小模型（llama.cpp 的 llama-server，如 Qwen3.5-0.8B / 2B）：意图判断与脱敏识别共用一个服务。
%%
%% 总开关 slm_enabled（缺省关）开着、且 slm_url 不为空时才可用；不可用时意图判断报错（有后备就改问后备）、
%% 脱敏只用规则。部署见 decision/slm/。
%%
%% 意图判断（路由选项 intent_engine = slm）：一道单选题、一次前向。选项用单字母 A、B、C……（每个字母是一个 token），
%% 最后一个字母是「以上都不是」；max_tokens = 1 + logprobs，读第一个 token 在各字母上的分布、归一化成概率，
%% 不低于 slm_min_prob 才算命中。⛔ 每条意图各问一道是非题：Qwen3.5 是混合注意力，llama.cpp 对它复用前缀有限，
%% N 道题等于把消息算 N 遍。Qwen3.5 的思考要关掉（chat_template_kwargs.enable_thinking = false），否则第一个 token 是思考。
%%
%% 脱敏识别：ner_chat/2 是 beamai_privacy_llama 的 chat_fun（提示词、JSON Schema、分块、缓存都在那边），这里只负责经
%% lg_http 发出去。
-module(lg_slm).

-export([enabled/0, classify/3, classify/4, ner_chat/2, labels/1, prompt/2, parse/3]).

-define(MAX_TEXT, 600).       %% 意图判断最多看用户消息的前 600 个字符：CPU prefill 约 8ms/字，
                              %% 600 字 ≈ 5s，刚好在 slm_timeout_ms 内；脱敏识别不受它影响（见 ner_chat）
-define(MAX_INTENTS, 25).     %% 意图用 A..Y，再多一个字母给「以上都不是」

%% @doc 小模型可用吗：开关 slm_enabled 开着且配了地址
-spec enabled() -> boolean().
enabled() ->
    lg_config:get(slm_enabled) =:= true andalso
        case lg_config:get(slm_url) of
            Url when is_binary(Url), Url =/= <<>> -> true;
            _ -> false
        end.

%% @doc 意图判断：{ok, Answer, Reply}，Answer 为 1..N 或 0（都不是 / 概率不足），Reply 为简短说明（日志用），
%% 格式同 lg_decision："i2 0.91（i1 0.03 / i2 0.91 / other 0.06）"。
-spec classify([binary()], binary(), timeout()) -> {ok, non_neg_integer(), binary()} | {error, binary()}.
classify(Intents, Text, Timeout) ->
    classify(Intents, Text, Timeout, lg_config:get(slm_min_prob)).

-spec classify([binary()], binary(), timeout(), number()) -> {ok, non_neg_integer(), binary()} | {error, binary()}.
classify(Intents, _Text, _Timeout, _MinProb) when length(Intents) > ?MAX_INTENTS ->
    {error, iolist_to_binary(["too many intents for the small model (max ", integer_to_binary(?MAX_INTENTS), ")"])};
classify(Intents, Text, Timeout, MinProb) ->
    Body = (base_body(prompt(Intents, clip(Text))))#{<<"max_tokens">> => 1,
                                                     <<"logprobs">> => true,
                                                     <<"top_logprobs">> => 20},
    case post(Body, Timeout) of
        {ok, Resp} -> parse(Intents, Resp, MinProb);
        {error, _} = E -> E
    end.

%% @doc beamai_privacy_llama 的 chat_fun：识别请求经 lg_http 发给 llama-server
-spec ner_chat([map()], map()) -> {ok, binary()} | {error, term()}.
ner_chat(Messages, Opts) ->
    Body = beamai_privacy_llama:chat_body(Messages, Opts#{model => lg_config:get(slm_model)}),
    case post(Body, maps:get(http_timeout, Opts, 30000)) of
        {ok, Resp} -> beamai_privacy_llama:chat_content(Resp);
        {error, Why} -> {error, Why}
    end.

%% @doc 意图条数 ⇒ 选项字母（N 个意图 + 1 个「以上都不是」）
-spec labels(non_neg_integer()) -> [binary()].
labels(N) -> [<<($A + I)>> || I <- lists:seq(0, N)].

%% @doc 单选题的对话消息
-spec prompt([binary()], binary()) -> [map()].
prompt(Intents, Text) ->
    Ls = labels(length(Intents)),
    Options = [[L, ". ", O, "\n"] || {L, O} <- lists:zip(Ls, Intents ++ [<<"以上都不是"/utf8>>])],
    [#{<<"role">> => <<"system">>,
       <<"content">> => <<"你是消息分类器。阅读用户消息，从选项中选出最符合的一项。只回答选项前的那个大写字母，不要解释。"/utf8>>},
     #{<<"role">> => <<"user">>,
       <<"content">> => iolist_to_binary([<<"消息：\n"/utf8>>, Text, <<"\n\n选项：\n"/utf8>>, Options,
                                          <<"\n只回答一个字母。"/utf8>>])}].

%% @doc 回复 ⇒ {ok, Answer, Reply}：第一个 token 的 top_logprobs 里各选项字母的概率（同一字母的变体合并，
%% 例如前导空格），在选项之间归一化。一个选项都不在前 20 里 ⇒ 错误（模型没按题作答）。
-spec parse([binary()], term(), number()) -> {ok, non_neg_integer(), binary()} | {error, binary()}.
parse(Intents, #{<<"choices">> := [#{<<"logprobs">> := #{<<"content">> := [#{<<"top_logprobs">> := Top} | _]}} | _]},
      MinProb) when is_list(Top) ->
    Ls = labels(length(Intents)),
    Raw = lists:foldl(fun(#{<<"token">> := T, <<"logprob">> := LP}, Acc) when is_binary(T), is_number(LP) ->
                              L = string:uppercase(string:trim(T)),
                              case lists:member(L, Ls) of
                                  true -> maps:update_with(L, fun(P) -> P + math:exp(LP) end, math:exp(LP), Acc);
                                  false -> Acc
                              end;
                         (_, Acc) -> Acc
                      end, #{}, Top),
    Sum = lists:sum(maps:values(Raw)),
    case Sum > 0 of
        false -> {error, <<"small model did not answer with an option letter">>};
        true ->
            Ps = [maps:get(L, Raw, 0.0) / Sum || L <- Ls],
            {Best, Idx} = lists:max([{P, I} || {I, P} <- lists:enumerate(Ps)]),
            N = length(Intents),
            Answer = if Idx =< N, Best >= MinProb -> Idx; true -> 0 end,
            Ids = [<<"i", (integer_to_binary(I))/binary>> || I <- lists:seq(1, N)] ++ [<<"other">>],
            {ok, Answer, iolist_to_binary([lists:nth(Idx, Ids), " ", prob(Best), <<"（"/utf8>>,
                                           lists:join(" / ", [[I, " ", prob(P)] || {I, P} <- lists:zip(Ids, Ps)]),
                                           <<"）"/utf8>>])}
    end;
parse(_Intents, #{<<"error">> := #{<<"message">> := M}}, _MinProb) when is_binary(M) ->
    {error, M};
parse(_Intents, _Resp, _MinProb) ->
    {error, <<"unexpected reply from small model (llama-server with logprobs required)">>}.

%%====================================================================
%% 内部函数
%%====================================================================

base_body(Messages) ->
    B = #{<<"messages">> => Messages,
          <<"temperature">> => 0,
          <<"stream">> => false,
          <<"chat_template_kwargs">> => #{<<"enable_thinking">> => false}},
    case lg_config:get(slm_model) of
        M when is_binary(M), M =/= <<>> -> B#{<<"model">> => M};
        _ -> B
    end.

post(Body, Timeout) ->
    case enabled() andalso lg_config:get(slm_url) of
        Url when is_binary(Url) ->
            H = [{<<"content-type">>, <<"application/json">>}, {<<"accept">>, <<"application/json">>}],
            case lg_http:request(<<"POST">>, endpoint(Url), H, json:encode(Body), Timeout, #{api => true}) of
                {ok, _, _, RB} ->
                    try {ok, json:decode(iolist_to_binary(RB))}
                    catch error:_ -> {error, <<"invalid JSON from small model">>}
                    end;
                {error, {http_error, S, _, B}} ->
                    {error, iolist_to_binary(["HTTP ", integer_to_binary(S), ": ", string:slice(B, 0, 200)])};
                {error, R} ->
                    {error, iolist_to_binary(io_lib:format("~0p", [R]))}
            end;
        _ ->
            {error, <<"local small model disabled (slm_enabled) or slm_url not set">>}
    end.

endpoint(Url) ->
    Base = string:trim(Url, trailing, "/"),
    <<Base/binary, "/v1/chat/completions">>.

clip(Text) ->
    case string:slice(Text, 0, ?MAX_TEXT) of
        S when is_binary(S) -> S;
        S -> unicode:characters_to_binary(S)
    end.

prob(P) -> float_to_binary(float(P), [{decimals, 2}]).
