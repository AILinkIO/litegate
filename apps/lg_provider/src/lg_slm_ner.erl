%% @doc 脱敏的模型识别：本地小模型从用户消息里摘出人名（PERSON）与具体地址（ADDRESS）。
%%
%% 进程是 beamai_privacy_llama（排队、按正文 SHA-256 缓存、并发上限、到点先回），注册名 lg_slm_ner；
%% 模型调用经 lg_slm:ner_chat/2 走 lg_http。并发上限 slm_concurrency 在启动时读（需重启），
%% 应与 llama-server 的槽数（-np）一致。
%%
%% 时限（脱敏设置 model.timeout_ms）：到点还有没读完的消息 ⇒ {error, {timeout, 段数}}（没读完的在后台接着读、进缓存）；
%% 模型调用出错（服务连不上、HTTP 错误）⇒ {error, 原因}。两种都由调用方按设置的失败处理（model.on_fail）处理（lg_web_llm）。
%%
%% 预热：识别进程起来后、以及 slm_url 第一次出现（或换了地址）时，向每个槽各发一段短文字，让系统提示与示例先进
%% llama-server 的提示缓存（2B 冷启动的第一次识别约 3.3 s，之后约 1 s）。预热失败只记日志。
-module(lg_slm_ner).

-export([start_link/0, active/0, active/1, entities/1, entities/2, time_phrase/1, warm_up/0]).

-define(MIN_CHARS, 3).

%% @doc 起识别进程并注册为 lg_slm_ner
-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    Opts = #{chat_fun => fun lg_slm:ner_chat/2,
             concurrency => max(1, lg_config:get(slm_concurrency)),
             deadline_ms => lg_config:get(redact_ner_timeout_ms),
             http_timeout => 60000},
    case beamai_privacy_llama:start_link(Opts) of
        {ok, Pid} ->
            true = register(?MODULE, Pid),
            persistent_term:erase({?MODULE, warmed}),
            _ = maybe_warm_up(),
            {ok, Pid};
        Other ->
            Other
    end.

%% @doc 整段只由时间词组成（「明天下午」「周三上午」「3点」）：小模型偶尔把它当成人名，丢掉。
%% beamai_privacy 的停用词表只认单个时间词，组合的在这里补
-spec time_phrase(binary()) -> boolean().
time_phrase(V) ->
    re:run(V, <<"^(?:今天|明天|昨天|前天|后天|大后天|今早|今晚|明早|明晚|上午|下午|晚上|中午|早上|傍晚|凌晨|夜里|"
                "周[一二三四五六日末]|星期[一二三四五六日天]|礼拜[一二三四五六日天]|今年|明年|去年|本周|下周|上周|"
                "[0-9一二三四五六七八九十两]+(?:点半?|时|分|号|日|月)|\\s)+$"/utf8>>, [unicode]) =/= nomatch.

%% @doc 这次请求要不要做模型识别（按当前脱敏设置）
-spec active() -> boolean().
active() ->
    active(lg_redact_cfg:engine()).

%% @doc 同 active/0，按给定的脱敏引擎：设置里的模型识别开着、人名 / 地址至少一类开着、
%% 小模型开着（slm_enabled，且配了地址）
-spec active(map()) -> boolean().
active(#{model := #{enabled := true}, ner_kinds := [_ | _]}) ->
    lg_slm:enabled() andalso whereis(?MODULE) =/= undefined andalso maybe_warm_up();
active(_) ->
    false.

%% @doc 立即预热（后台进程里做，不阻塞调用方）
-spec warm_up() -> ok.
warm_up() ->
    Url = lg_config:get(slm_url),
    persistent_term:put({?MODULE, warmed}, Url),
    N = max(1, lg_config:get(slm_concurrency)),
    _ = spawn(fun() ->
                  Texts = [<<"warm-up ", (integer_to_binary(I))/binary>> || I <- lists:seq(1, N)],
                  case whereis(?MODULE) of
                      undefined -> ok;
                      Pid ->
                          case beamai_privacy_llama:detect(Pid, Texts, #{deadline_ms => 120000}) of
                              {ok, _} -> logger:info("lg_slm_ner: warmed up ~b slot(s) at ~ts", [N, Url]);
                              {error, R} -> logger:warning("lg_slm_ner: warm-up failed: ~0p", [R])
                          end
                  end
              end),
    ok.

%% 配了地址且这个地址还没预热过 ⇒ 预热；总是回 true（给 active/0 串着用）
maybe_warm_up() ->
    case lg_slm:enabled() andalso persistent_term:get({?MODULE, warmed}, undefined) =/= lg_config:get(slm_url) of
        true -> warm_up();
        false -> ok
    end,
    true.

%% @doc 一批用户文字 ⇒ 认出的实体 [{Kind, Text}]（去重；Kind 为 <<"PERSON">> | <<"ADDRESS">>）
-spec entities([binary()]) -> {ok, [{binary(), binary()}]} | {error, term()}.
entities(Texts) ->
    #{model := #{timeout_ms := Ms}} = lg_redact_cfg:engine(),
    entities(Texts, Ms).

-spec entities([binary()], non_neg_integer()) ->
          {ok, [{binary(), binary()}]} | {error, {timeout, pos_integer()}} | {error, term()}.
entities(Texts0, Deadline) ->
    Texts = lists:usort([T || T <- Texts0, is_binary(T), string:length(T) >= ?MIN_CHARS]),
    case {Texts, whereis(?MODULE)} of
        {[], _} -> {ok, []};
        {_, undefined} -> {error, <<"small model detector not running">>};
        {_, Pid} ->
            case beamai_privacy_llama:detect(Pid, Texts, #{deadline_ms => Deadline, on_timeout => error}) of
                {ok, PerText} ->
                    {ok, lists:usort([{K, V}
                                      || {T, Spans} <- lists:zip(Texts, PerText),
                                         #{start := S, 'end' := E, kind := K} <- Spans,
                                         V <- [binary:part(T, S, E - S)],
                                         not time_phrase(V)])};
                {error, _} = Err ->
                    Err
            end
    end.
