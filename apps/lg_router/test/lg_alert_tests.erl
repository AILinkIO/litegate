-module(lg_alert_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("lg_core/include/lg_core.hrl").

alert_test_() ->
    {setup,
     fun() ->
             Dir = lg_core_test_util:start(),
             {ok, _} = application:ensure_all_started(lg_router),
             Port = lg_mock_upstream:start(),
             {Dir, Port}
     end,
     fun({Dir, _}) ->
             lg_mock_upstream:stop(),
             application:stop(lg_router),
             lg_core_test_util:stop(Dir)
     end,
     fun({_, Port}) ->
             [?_test(config_validation(Port)),
              ?_test(upstream_down(Port)),
              ?_test(budget(Port)),
              ?_test(budget_english(Port)),
              ?_test(plan_quota(Port)),
              ?_test(catalog(Port)),
              ?_test(login_brute_force(Port)),
              ?_test(redact_ner_failed(Port)),
              ?_test(test_channel(Port)),
              ?_test(rules_cache(Port)),
              ?_test(upstream_flap(Port)),
              {timeout, 30, ?_test(sender_bounded())}]   %% 放最后：发送进程会积压到用例结束
     end}.

hook(Port) -> iolist_to_binary(["http://127.0.0.1:", integer_to_list(Port), "/hook"]).

channel(Port) ->
    {ok, #lg_channel{id = Id}} = lg_alerts:create_channel(#{<<"name">> => <<"hook">>, <<"type">> => <<"webhook">>,
                                                             <<"url">> => hook(Port)}),
    Id.

rule(Event, Threshold, Ch) ->
    {ok, #lg_alert_rule{id = Id}} = lg_alerts:create_rule(#{<<"event">> => Event, <<"threshold">> => Threshold,
                                                            <<"channels">> => [Ch]}),
    Id.

reset() ->
    [ok = lg_alerts:delete_rule(Id) || #lg_alert_rule{id = Id} <- lg_alerts:rules()],
    ets:insert(lg_mock_upstream, {requests, []}).

%% 等待模拟 webhook 收到 N 条通知，返回各条的 event / title
hooks(N) -> hooks(N, 100).
hooks(N, 0) -> error({expected_hooks, N, lg_mock_upstream:requests()});
hooks(N, Left) ->
    ok = lg_alert:flush(),
    case [B || #{path := <<"/hook">>, body := B} <- lg_mock_upstream:requests()] of
        L when length(L) >= N -> L;
        _ -> timer:sleep(20), hooks(N, Left - 1)
    end.

expect(N) -> [lg_mock_upstream:expect({json, 200, #{}, #{}}) || _ <- lists:seq(1, N)].

config_validation(Port) ->
    ?assertEqual({error, {invalid, <<"type">>}},
                 lg_alerts:create_channel(#{<<"name">> => <<"x">>, <<"type">> => <<"sms">>, <<"url">> => hook(Port)})),
    ?assertEqual({error, {invalid, <<"url">>}},
                 lg_alerts:create_channel(#{<<"name">> => <<"x">>, <<"type">> => <<"wecom">>, <<"url">> => <<"nope">>})),
    Ch = channel(Port),
    [#{<<"url_hint">> := Hint, <<"has_secret">> := false}] =
        [lg_alerts:channel_to_map(C) || #lg_channel{id = I} = C <- lg_alerts:channels(), I =:= Ch],
    ?assertEqual(<<"http://127.0.0.1/…hook"/utf8>>, Hint),
    ?assertEqual({error, {invalid, <<"channels">>}},
                 lg_alerts:create_rule(#{<<"event">> => <<"budget">>, <<"channels">> => [<<"missing">>]})),
    ?assertEqual({error, {invalid, <<"event">>}}, lg_alerts:create_rule(#{<<"event">> => <<"nope">>})),
    {ok, R} = lg_alerts:create_rule(#{<<"event">> => <<"plan_quota">>, <<"channels">> => [Ch]}),
    ?assertMatch(#{<<"threshold">> := 90}, lg_alerts:rule_to_map(R)),
    %% 删除渠道时从规则中移除
    ok = lg_alerts:delete_channel(Ch),
    ?assertMatch([#lg_alert_rule{channels = []}], lg_alerts:rules()),
    reset().

login_brute_force(Port) ->
    reset(),
    Ch = channel(Port),
    rule(<<"login_brute_force">>, 3, Ch),
    expect(1),
    Peer = {192, 0, 2, 24},
    [ok = lg_login_guard:failure(<<"admin">>, Peer) || _ <- lists:seq(1, 3)],
    [B] = hooks(1),
    ?assertMatch(#{<<"event">> := <<"login_brute_force">>, <<"level">> := <<"warning">>,
                   <<"data">> := #{<<"username">> := <<"admin">>, <<"peer">> := <<"192.0.2.24">>,
                                   <<"failures">> := 3}}, B),
    ok = lg_login_guard:reset(),
    reset().

%% 1 分钟内失败次数达到阈值才告警；静默期内不重复
redact_ner_failed(Port) ->
    reset(),
    Ch = channel(Port),
    rule(<<"redact_ner_failed">>, 3, Ch),
    expect(1),
    [ok = lg_alert:redact_ner_failed(timeout, rules) || _ <- lists:seq(1, 2)],
    ok = lg_alert:flush(),
    ?assertEqual([], lg_mock_upstream:requests()),
    ok = lg_alert:redact_ner_failed(error, blocked),
    [B] = hooks(1),
    ?assertMatch(#{<<"event">> := <<"redact_ner_failed">>, <<"level">> := <<"warning">>,
                   <<"data">> := #{<<"failures">> := 3, <<"kind">> := <<"error">>, <<"action">> := <<"blocked">>}}, B),
    ok = lg_alert:redact_ner_failed(error, blocked),
    ok = lg_alert:flush(),
    ?assertEqual(1, length(lg_mock_upstream:requests())),
    reset().

upstream_down(Port) ->
    reset(),
    ok = lg_config:set(alert_recover_ms, 0),      %% 第一次成功即恢复
    Ch = channel(Port),
    rule(<<"upstream_down">>, 2, Ch),
    {ok, #lg_credential{id = C}} = lg_credentials:create(#{<<"name">> => <<"up">>, <<"protocol">> => <<"openai">>,
                                                           <<"base_url">> => <<"https://x.test/v1">>}),
    T = {C, <<"m">>},
    expect(2),
    ok = lg_health:record(T, server, 10, <<"boom">>),
    ok = lg_health:record(T, client, 10, <<"bad request">>),   %% 请求错误不计入
    ?assertEqual([], [B || #{path := <<"/hook">>, body := B} <- lg_mock_upstream:requests()]),
    ok = lg_health:record(T, timeout, 10, undefined),
    ok = lg_health:record(T, server, 10, <<"again">>),         %% 已告警，不重复
    ok = lg_health:record(T, ok, 10, undefined),               %% 恢复
    [Down, Up] = hooks(2),
    ?assertMatch(#{<<"event">> := <<"upstream_down">>, <<"level">> := <<"critical">>,
                   <<"title">> := <<"上游故障：up / m"/utf8>>, <<"data">> := #{<<"failures">> := 2}}, Down),
    ?assertMatch(#{<<"level">> := <<"info">>, <<"title">> := <<"上游已恢复：up / m"/utf8>>}, Up),
    %% 通知记录带发送结果
    timer:sleep(100),
    [#{event := upstream_down, level := info, deliveries := [#{status := ok}]}, #{level := critical} | _] =
        lg_alert:history(10),
    ok = lg_config:unset(alert_recover_ms).

budget(Port) ->
    reset(),
    Ch = channel(Port),
    rule(<<"budget">>, 50, Ch),
    {ok, K, #lg_api_key{id = KeyId}} = lg_api_keys:create(#{<<"name">> => <<"spender">>}),
    _ = K,
    {ok, _} = lg_limits:set_budget({key, KeyId}, #{<<"period">> => <<"day">>, <<"max_usd">> => 1}),
    expect(1),
    ok = lg_budget:add(KeyId, undefined, [], 0.3),
    ok = lg_budget:add(KeyId, undefined, [], 0.3),     %% 60% → 告警
    ok = lg_budget:add(KeyId, undefined, [], 0.3),     %% 本周期不再重复
    [B] = hooks(1),
    timer:sleep(50),
    ?assertEqual(1, length([X || #{path := <<"/hook">>} = X <- lg_mock_upstream:requests()])),
    ?assertMatch(#{<<"event">> := <<"budget">>, <<"title">> := <<"预算告警：API Key spender"/utf8>>,
                   <<"data">> := #{<<"max_usd">> := 1}}, B).

%% alert_language = en：通知标题与正文为英文；改回后恢复中文
budget_english(Port) ->
    reset(),
    ok = lg_config:set(alert_language, <<"en">>),
    ?assertEqual(en, lg_alert:lang()),
    Ch = channel(Port),
    rule(<<"budget">>, 50, Ch),
    {ok, _, #lg_api_key{id = KeyId}} = lg_api_keys:create(#{<<"name">> => <<"spender-en">>}),
    {ok, _} = lg_limits:set_budget({key, KeyId}, #{<<"period">> => <<"day">>, <<"max_usd">> => 1}),
    expect(1),
    ok = lg_budget:add(KeyId, undefined, [], 0.6),
    [B] = hooks(1),
    ?assertMatch(#{<<"event">> := <<"budget">>, <<"title">> := <<"Budget alert: API Key spender-en">>}, B),
    #{<<"text">> := Text} = B,
    ?assertMatch({match, _}, re:run(Text, <<"^Today: \\$0\\.6000 / \\$1\\.00 used \\(60\\.0%\\), reached the 50% threshold$">>)),
    ok = lg_config:unset(alert_language),
    ?assertEqual(zh, lg_alert:lang()),
    reset().

%% 每个事件两种语言都有文案；英文不含中日韩字符
copy_test() ->
    Cases = [{test, []},
             {upstream_down, [<<"up / m">>, 1, server, <<"boom">>]},
             {upstream_down, [<<"up / m">>, 3, timeout, <<>>]},
             {upstream_recovered, [<<"up / m">>]},
             {budget, [<<"API Key k">>, month, 1.5, 2.0, 75.0, 50]},
             {plan_quota, [<<"GLM">>, <<"5h">>, 95, 90, <<"at 2026-11-25 14:00">>]},
             {plan_quota, [<<"GLM">>, <<"5h">>, 100, 90, <<"at 2026-11-25 14:00">>]},
             {plan_recovered, [<<"GLM">>, <<"5h">>]},
             {balance_low, [<<"DS">>, <<"1.00 CNY">>, 10]},
             {balance_recovered, [<<"DS">>, <<"20.00 CNY">>]},
             {login_brute_force, [<<"192.0.2.1">>, <<"admin">>, 5]},
             {catalog_sync_failed, []},
             {redact_ner_failed, [3, timeout, rules]},
             {redact_ner_failed, [1, error, blocked]}],
    [begin
         {ZT, ZX} = lg_alert:copy(zh, E, A),
         {ET, EX} = lg_alert:copy(en, E, A),
         ?assert(is_binary(ZT) andalso is_binary(ZX) andalso ZT =/= <<>>),
         ?assertEqual(nomatch, re:run(<<ET/binary, EX/binary>>, "[\\x{3000}-\\x{9fff}\\x{ff00}-\\x{ffef}]", [unicode]))
     end || {E, A} <- Cases],
    ?assertEqual({<<"Upstream down: up / m">>, <<"1 consecutive failure, last error: server boom">>},
                 lg_alert:copy(en, upstream_down, [<<"up / m">>, 1, server, <<"boom">>])),
    ?assertEqual({<<"Plan quota exhausted: GLM">>, <<"5h window 100% used (threshold 90%), resets at 2026-11-25 14:00">>},
                 lg_alert:copy(en, plan_quota, [<<"GLM">>, <<"5h">>, 100, 90, <<"at 2026-11-25 14:00">>])),
    ?assertEqual({<<"上游故障：up / m"/utf8>>, <<"连续失败 3 次，最近错误：timeout "/utf8>>},
                 lg_alert:copy(zh, upstream_down, [<<"up / m">>, 3, timeout, <<>>])).

plan_quota(Port) ->
    reset(),
    Ch = channel(Port),
    rule(<<"plan_quota">>, 90, Ch),
    At = lg_time:now_ms() + 3600000,
    W = fun(U, R) -> #{windows => [#{name => <<"5h">>, used_pct => U, resets_at => R}]} end,
    expect(2),
    ok = lg_alert:plan_status(<<"cred_x">>, <<"GLM">>, W(50, At)),
    ok = lg_alert:plan_status(<<"cred_x">>, <<"GLM">>, W(95, At)),
    ok = lg_alert:plan_status(<<"cred_x">>, <<"GLM">>, W(100, At)),   %% 同一窗口周期不重复
    ok = lg_alert:plan_status(<<"cred_x">>, <<"GLM">>, W(3, At + 5 * 3600000)),
    [Hit, Rec] = hooks(2),
    ?assertMatch(#{<<"title">> := <<"套餐额度告警：GLM"/utf8>>, <<"data">> := #{<<"used_pct">> := 95}}, Hit),
    ?assertMatch(#{<<"title">> := <<"套餐额度已恢复：GLM"/utf8>>}, Rec).

catalog(Port) ->
    reset(),
    Ch = channel(Port),
    rule(<<"catalog_sync_failed">>, null, Ch),
    expect(1),
    ok = lg_db:write(#lg_meta{key = catalog_sync, value = #{status => error, error => <<"timeout">>,
                                                           at => lg_time:now_ms(), source => <<"models.dev">>}}),
    lg_alert ! check,
    [B] = hooks(1),
    ?assertMatch(#{<<"event">> := <<"catalog_sync_failed">>, <<"text">> := <<"timeout">>}, B).

test_channel(Port) ->
    reset(),
    Ch = channel(Port),
    lg_mock_upstream:expect({json, 200, #{}, #{}}),
    ?assertEqual(ok, lg_alert:test_channel(Ch)),
    lg_mock_upstream:expect({json, 500, #{}, <<"down">>}),
    ?assertEqual({error, <<"HTTP 500: down">>}, lg_alert:test_channel(Ch)),
    ?assertEqual({error, not_found}, lg_alert:test_channel(<<"nope">>)).

%% T27：规则缓存随规则增删改刷新；没有启用规则的事件不投递
rules_cache(Port) ->
    reset(),
    ?assertNot(lg_alerts:has_rules(budget)),
    Ch = channel(Port),
    Id = rule(<<"budget">>, 50, Ch),
    ?assert(lg_alerts:has_rules(budget)),
    ?assertMatch([#lg_alert_rule{id = Id, threshold = 50}], lg_alerts:rules(budget)),
    {ok, _} = lg_alerts:update_rule(Id, #{<<"threshold">> => 70}),
    ?assertMatch([#lg_alert_rule{threshold = 70}], lg_alerts:rules(budget)),
    {ok, _} = lg_alerts:update_rule(Id, #{<<"enabled">> => false}),
    ?assertNot(lg_alerts:has_rules(budget)),
    {ok, _} = lg_alerts:update_rule(Id, #{<<"enabled">> => true}),
    ok = lg_alerts:delete_channel(Ch),
    ?assertMatch([#lg_alert_rule{channels = []}], lg_alerts:rules(budget)),
    ok = lg_alerts:delete_rule(Id),
    ?assertEqual([], lg_alerts:rules(budget)),
    ?assertNot(lg_alerts:has_rules(budget)).

%% T27：目标故障 / 恢复反复抖动只产生一对告警 / 恢复（恢复需持续健康 alert_recover_ms）；
%% 恢复后静默期内再次故障不再通知
upstream_flap(Port) ->
    reset(),
    ok = lg_config:set(alert_recover_ms, 300),
    Ch = channel(Port),
    rule(<<"upstream_down">>, 2, Ch),
    {ok, #lg_credential{id = C}} = lg_credentials:create(#{<<"name">> => <<"flap">>, <<"protocol">> => <<"openai">>,
                                                           <<"base_url">> => <<"https://x.test/v1">>}),
    T = {C, <<"m">>},
    expect(2),
    [begin
         ok = lg_health:record(T, server, 10, <<"boom">>),
         ok = lg_health:record(T, server, 10, <<"boom">>),
         ok = lg_health:record(T, ok, 10, undefined)
     end || _ <- lists:seq(1, 10)],
    timer:sleep(500),
    [Down, Up] = hooks(2),
    ?assertMatch(#{<<"title">> := <<"上游故障：flap / m"/utf8>>}, Down),
    ?assertMatch(#{<<"title">> := <<"上游已恢复：flap / m"/utf8>>}, Up),
    %% 静默期（默认 30 分钟）内再次故障并恢复：不通知
    ok = lg_health:record(T, server, 10, <<"boom">>),
    ok = lg_health:record(T, server, 10, <<"boom">>),
    ok = lg_health:record(T, ok, 10, undefined),
    timer:sleep(500),
    ok = lg_alert:flush(),
    ?assertEqual(2, length([B || #{path := <<"/hook">>, body := B} <- lg_mock_upstream:requests()])),
    ok = lg_config:unset(alert_recover_ms).

%% T27：渠道不可达时发送进程逐条重试积压，邮箱不超过 1000 条，多出的记为 dropped 并计数
sender_bounded() ->
    reset(),
    {ok, #lg_channel{id = Ch}} = lg_alerts:create_channel(#{<<"name">> => <<"dead">>, <<"type">> => <<"webhook">>,
                                                            <<"url">> => <<"http://127.0.0.1:1/hook">>}),
    rule(<<"login_brute_force">>, 3, Ch),
    Dropped = fun() -> case ets:lookup(lg_metrics, {litegate_alert_dropped_total, []}) of
                           [{_, N}] -> N;
                           [] -> 0
                       end
              end,
    D0 = Dropped(),
    #{level := Level} = logger:get_primary_config(),
    ok = logger:set_primary_config(level, error),
    try
        [ok = lg_alert:login_brute_force(<<"u">>, {192, 0, 2, 1}, 3) || _ <- lists:seq(1, 1200)],
        _ = sys:get_state(lg_alert),          %% 等事件处理完
        Sender = element(tuple_size(sys:get_state(lg_alert)), sys:get_state(lg_alert)),
        {message_queue_len, Len} = erlang:process_info(Sender, message_queue_len),
        ?assert(Len =< 1000),
        ?assert(Dropped() - D0 >= 199),
        ?assertMatch([#{deliveries := [#{status := dropped}]} | _], lg_alert:history(1))
    after
        logger:set_primary_config(level, Level)
    end.
