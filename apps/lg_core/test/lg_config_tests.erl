-module(lg_config_tests).

-include_lib("eunit/include/eunit.hrl").

-export([log/2]).  %% logger 处理器回调（env_invalid_falls_back 用）

config_test_() ->
    {setup, fun lg_core_test_util:start/0, fun lg_core_test_util:stop/1,
     [?_test(layers()),
      ?_test(env_conversion()),
      ?_test(env_typed()),
      ?_test(env_invalid_falls_back()),
      ?_test(coerce()),
      ?_test(unknown_key()),
      ?_test(all_sources()),
      ?_test(invalidate_all()),
      ?_test(concurrent_set_get())]}.

%% T18：缓存随 lg_core 启停，重启后不会读到上一轮运行参数
restart_clears_cache_test() ->
    Dir1 = lg_core_test_util:start(),
    ok = lg_config:set(upstream_timeout_ms, 1234),
    ?assertEqual(1234, lg_config:get(upstream_timeout_ms)),
    lg_core_test_util:stop(Dir1),
    Dir2 = lg_core_test_util:start(),
    try ?assertEqual(300000, lg_config:get(upstream_timeout_ms))
    after lg_core_test_util:stop(Dir2)
    end.

layers() ->
    K = upstream_timeout_ms,
    ?assertEqual(300000, lg_config:get(K)),                       %% 默认值
    application:set_env(lg_core, K, 1000),
    ?assertEqual(1000, lg_config:get(K)),                         %% sys.config（不缓存，实时读）                         %% sys.config
    with_env("LITEGATE_UPSTREAM_TIMEOUT_MS", "2000",
             fun() ->
                 ?assertEqual(2000, lg_config:get(K)),             %% 环境变量
                 ok = lg_config:set(K, 3000),
                 ?assertEqual(3000, lg_config:get(K)),             %% 运行参数
                 ok = lg_config:unset(K),
                 ?assertEqual(2000, lg_config:get(K))
             end),
    application:unset_env(lg_core, K),
    ?assertEqual(300000, lg_config:get(K)).

env_conversion() ->
    with_env("LITEGATE_RECORD_MESSAGES", "false",
             fun() -> ?assertEqual(false, lg_config:get(record_messages)) end),
    with_env("LITEGATE_CATALOG_URL", "http://x",
             fun() -> ?assertEqual(<<"http://x">>, lg_config:get(catalog_url)) end).

%% 缺省值是小数 / 选项的参数：环境变量也按类型转换（原先原样传文本，算术处崩、选项匹配不上）
env_typed() ->
    with_env("LITEGATE_OUT_RATE_FACTOR", "0.5",
             fun() -> ?assertEqual(0.5, lg_config:get(out_rate_factor)) end),
    with_env("LITEGATE_SLM_MIN_PROB", "1",
             fun() -> ?assertEqual(1.0, lg_config:get(slm_min_prob)) end),
    with_env("LITEGATE_LAYA_MIN_PROB", " 0.25 ",
             fun() -> ?assertEqual(0.25, lg_config:get(laya_min_prob)) end),
    with_env("LITEGATE_DECISION_MIN_PROB", "8.0e-1",
             fun() -> ?assertEqual(0.8, lg_config:get(decision_min_prob)) end),
    with_env("LITEGATE_OUT_RATE_WAIT", "fail",
             fun() -> ?assertEqual(fail, lg_config:get(out_rate_wait)) end),
    with_env("LITEGATE_OUT_RATE_WAIT", "queue",
             fun() -> ?assertEqual(queue, lg_config:get(out_rate_wait)) end),
    with_env("LITEGATE_ALERT_LANGUAGE", "en",
             fun() -> ?assertEqual(<<"en">>, lg_config:get(alert_language)) end),
    with_env("LITEGATE_REDACT_NER_ON_FAIL", "block",
             fun() -> ?assertEqual(<<"block">>, lg_config:get(redact_ner_on_fail)) end),
    with_env("LITEGATE_TIMEZONE_OFFSET_MIN", "-300",
             fun() -> ?assertEqual(-300, lg_config:get(timezone_offset_min)) end),
    [with_env("LITEGATE_RECORD_MESSAGES", T,
              fun() -> ?assertEqual(Want, lg_config:get(record_messages)) end)
     || {T, Want} <- [{"TRUE", true}, {"on", true}, {"1", true}, {"0", false}, {"No", false}, {"off", false}]],
    %% 来源仍记为环境变量
    with_env("LITEGATE_OUT_RATE_FACTOR", "0.5",
             fun() ->
                     ?assertMatch([#{value := 0.5, source := env}],
                                  [E || E = #{key := out_rate_factor} <- lg_config:all()])
             end).

%% 非法值：记警告、忽略，回落到 sys.config / 默认值（不再在读取处崩溃，也不把布尔的乱写当成 false）
env_invalid_falls_back() ->
    Cases = [{"LITEGATE_OUT_RATE_FACTOR", "fast", out_rate_factor, 0.7},
             {"LITEGATE_SLM_MIN_PROB", "0.5x", slm_min_prob, 0.6},
             {"LITEGATE_OUT_RATE_WAIT", "drop", out_rate_wait, queue},
             {"LITEGATE_OUT_RATE_WAIT", "QUEUE ", out_rate_wait, queue},
             {"LITEGATE_ALERT_LANGUAGE", "fr", alert_language, <<"zh">>},
             {"LITEGATE_REDACT_NER_ON_FAIL", "skip", redact_ner_on_fail, <<"rules">>},
             {"LITEGATE_UPSTREAM_TIMEOUT_MS", "30s", upstream_timeout_ms, 300000},
             {"LITEGATE_QUEUE_LIMIT", "1.5", queue_limit, 32},
             {"LITEGATE_RECORD_MESSAGES", "maybe", record_messages, true}],
    [with_env(Name, Value,
              fun() ->
                      ?assertEqual(Default, lg_config:get(Key)),
                      ?assertMatch([#{value := Default, source := default}],
                                   [E || E = #{key := K} <- lg_config:all(), K =:= Key]),
                      ?assertEqual(ok, lg_config:check_env())
              end)
     || {Name, Value, Key, Default} <- Cases],
    %% sys.config 有值时回落到 sys.config
    application:set_env(lg_core, out_rate_factor, 0.9),
    try with_env("LITEGATE_OUT_RATE_FACTOR", "nan",
                 fun() -> ?assertEqual(0.9, lg_config:get(out_rate_factor)) end)
    after application:unset_env(lg_core, out_rate_factor)
    end,
    %% 非法值在日志里报一次（同一取值不重复）
    logger:add_handler(?MODULE, ?MODULE, #{config => self()}),
    try
        with_env("LITEGATE_OUT_RATE_WAIT", "later",
                 fun() ->
                         ok = lg_config:check_env(),
                         ok = lg_config:check_env(),
                         _ = lg_config:get(out_rate_wait),
                         Hits = [M || M <- logged(), string:find(M, "LITEGATE_OUT_RATE_WAIT=later") =/= nomatch],
                         ?assertMatch([_], Hits),
                         ?assertNotEqual(nomatch, string:find(hd(Hits), "queue | fail"))
                 end)
    after logger:remove_handler(?MODULE)
    end.

%% 控制台 / 配置导入的 JSON 值按参数类型转换
coerce() ->
    ?assertEqual({ok, 0.5}, lg_config:coerce(out_rate_factor, 0.5)),
    ?assertEqual({ok, 1.0}, lg_config:coerce(slm_min_prob, 1)),
    ?assertEqual(error, lg_config:coerce(slm_min_prob, <<"0.5">>)),
    ?assertEqual({ok, fail}, lg_config:coerce(out_rate_wait, <<"fail">>)),
    ?assertEqual({ok, queue}, lg_config:coerce(out_rate_wait, queue)),
    ?assertEqual(error, lg_config:coerce(out_rate_wait, <<"drop">>)),
    ?assertEqual({ok, <<"en">>}, lg_config:coerce(alert_language, <<"en">>)),
    ?assertEqual(error, lg_config:coerce(alert_language, <<"fr">>)),
    ?assertEqual({ok, 5}, lg_config:coerce(route_max_attempts, 5)),
    ?assertEqual(error, lg_config:coerce(route_max_attempts, 5.5)),
    ?assertEqual(error, lg_config:coerce(record_messages, <<"true">>)),
    ?assertEqual({ok, <<"x">>}, lg_config:coerce(catalog_url, <<"x">>)),
    ?assertEqual(error, lg_config:coerce(nope, 1)),
    %% 每个参数的缺省值都能通过自己的类型检查（data_dir 是只读的字符串列表，除外）
    [?assertEqual({ok, D}, lg_config:coerce(K, D))
     || {K, D} <- maps:to_list(lg_config:defaults()), K =/= data_dir].

%% logger 处理器：把格式化后的消息发给测试进程
log(#{msg := Msg}, #{config := Pid}) ->
    Text = case Msg of
               {report, R} -> io_lib:format("~tp", [R]);
               {string, S} -> S;
               {F, A} -> io_lib:format(F, A)
           end,
    Pid ! {logged, lists:flatten(io_lib:format("~ts", [Text]))}.

logged() ->
    receive {logged, M} -> [M | logged()] after 100 -> [] end.

unknown_key() ->
    ?assertError({unknown_config, nope}, lg_config:get(nope)),
    ?assertError({unknown_config, nope}, lg_config:set(nope, 1)).

all_sources() ->
    ok = lg_config:set(record_messages, false),
    All = lg_config:all(),
    ?assertMatch([#{value := false, source := runtime}],
                 [E || E = #{key := record_messages} <- All]),
    ?assertMatch([#{source := default}],
                 [E || E = #{key := session_ttl_ms} <- All]),
    ok = lg_config:unset(record_messages).

%% T18：导入等直接写 lg_setting 的路径靠 invalidate_all/0 让缓存失效
invalidate_all() ->
    K = upstream_timeout_ms,
    ?assertEqual(300000, lg_config:get(K)),
    ok = mnesia:dirty_write({lg_setting, K, 4321, 0}),
    ?assertEqual(300000, lg_config:get(K)),                       %% 仍命中缓存
    ok = lg_config:invalidate_all(),
    ?assertEqual(4321, lg_config:get(K)),
    ok = lg_config:unset(K).

%% T18：并发 set 与 get 交错后，缓存值必须等于最后一次写入（旧快照回填不能覆盖失效）
concurrent_set_get() ->
    K = route_max_attempts,
    Stop = atomics:new(1, []),
    Self = self(),
    Readers = [spawn_link(fun() -> read_loop(K, Stop), Self ! {done, self()} end) || _ <- lists:seq(1, 8)],
    [ok = lg_config:set(K, N) || N <- lists:seq(1, 2000)],
    atomics:put(Stop, 1, 1),
    [receive {done, P} -> ok end || P <- Readers],
    ?assertEqual(2000, lg_config:get(K)),
    ok = lg_config:unset(K).

read_loop(K, Stop) ->
    case atomics:get(Stop, 1) of
        1 -> ok;
        _ -> _ = lg_config:get(K), read_loop(K, Stop)
    end.

%% 环境变量层首次读取后缓存，测试中途修改需 invalidate_all/0
with_env(Name, Value, Fun) ->
    os:putenv(Name, Value),
    ok = lg_config:invalidate_all(),
    try Fun() after os:unsetenv(Name), lg_config:invalidate_all() end.
