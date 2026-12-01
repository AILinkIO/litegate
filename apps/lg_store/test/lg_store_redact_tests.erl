-module(lg_store_redact_tests).

-include_lib("eunit/include/eunit.hrl").

-define(DAY, 86400000).
-define(SK, <<"sk-live0123456789abcdefghijkl">>).

redact_store_test_() ->
    {foreach,
     fun() ->
             Dir = lg_core_test_util:start(),
             {ok, _} = application:ensure_all_started(lg_store),
             Dir
     end,
     fun(Dir) ->
             application:stop(lg_store),
             lg_core_test_util:stop(Dir)
     end,
     [?_test(per_request_and_summary()),
      ?_test(summary_flows()),
      ?_test(values_by_digest()),
      ?_test(values_retention_and_cap())]}.

id_at(Ms, Seq) ->
    lg_store_keys:id(lg_store_keys:log_key(Ms * 1000, Seq)).

log(Id, Key, Cred, Redaction) ->
    maps:merge(#{id => Id, route => <<"gpt">>, key_id => Key, user_id => <<"u">>, credential => Cred,
                 upstream_model => <<"up">>, status => 200, cost => 0.0,
                 usage => #{input => 1, output => 1, cache_read => 0, cache_write => 0}},
               case Redaction of undefined -> #{}; R -> #{redaction => R} end).

red(Types, Sources, Groups) ->
    #{types => Types, warned => #{}, sources => Sources, groups => Groups, ner => off}.

summary_flows() ->
    Now = lg_time:now_ms(),
    %% 计数递减，让两侧前 8 名与「其他」稳定；k9/k10、c9/c10 并入 other
    lists:foreach(fun(I) ->
                          K = <<"k", (integer_to_binary(I))/binary>>,
                          C = <<"c", (integer_to_binary(I))/binary>>,
                          M = <<"m", (integer_to_binary(I))/binary>>,
                          N = 11 - I,
                          R = red(#{<<"EMAIL">> => N}, #{rule => N}, #{pii => N}),
                          L = maps:merge(log(id_at(Now - 1000 + I, I), K, C, R), #{upstream_model => M}),
                          ok = lg_store:record(L, undefined)
                  end, lists:seq(1, 10)),
    Q = #{from => Now - ?DAY, to => Now + 1},
    S = lg_store_redact:summary(Q),
    F = maps:get(flows, S),
    ?assertEqual(<<"credential">>, maps:get(to, F)),
    ?assertEqual([#{from => <<"k", (integer_to_binary(I))/binary>>,
                    to => <<"c", (integer_to_binary(I))/binary>>, total => 11 - I}
                  || I <- lists:seq(1, 8)]
                     ++ [#{from => <<"other">>, to => <<"other">>, total => 3}],
                  maps:get(links, F)),
    ?assertEqual(#{from => 3, to => 3}, maps:get(other, F)),
    FM = lg_store_redact:summary(Q#{flow_to => model}),
    FMLinks = maps:get(links, maps:get(flows, FM)),
    ?assertEqual(<<"model">>, maps:get(to, maps:get(flows, FM))),
    ?assertEqual([#{from => <<"k", (integer_to_binary(I))/binary>>,
                    to => <<"m", (integer_to_binary(I))/binary>>, total => 11 - I}
                  || I <- lists:seq(1, 8)]
                     ++ [#{from => <<"other">>, to => <<"other">>, total => 3}],
                  FMLinks).

per_request_and_summary() ->
    Now = lg_time:now_ms(),
    A = id_at(Now - 2 * ?DAY, 1), B = id_at(Now - 1000, 2), C = id_at(Now - 500, 3), Plain = id_at(Now - 100, 4),
    ok = lg_store:record(log(A, <<"k1">>, <<"c1">>, red(#{<<"EMAIL">> => 2}, #{rule => 2}, #{pii => 2})), undefined),
    ok = lg_store:record(log(B, <<"k1">>, <<"c2">>, red(#{<<"API_KEY">> => 1, <<"PERSON">> => 1},
                                                           #{rule => 1, model => 1}, #{secret => 1, pii => 1})), undefined),
    ok = lg_store:record(log(C, <<"k2">>, <<"c2">>, (red(#{}, #{}, #{network => 1}))#{warned => #{<<"IP">> => 1}}), undefined),
    ok = lg_store:record(log(Plain, <<"k1">>, <<"c1">>, undefined), undefined),
    %% 按请求：只列有命中的；按分组 / 小模型 / 上游筛
    Ids = fun(Q) -> [I || #{id := I} <- maps:get(items, lg_store:logs(Q#{redacted_only => true}))] end,
    ?assertEqual([C, B, A], Ids(#{})),
    ?assertEqual([B, A], Ids(#{redact_group => pii})),
    ?assertEqual([B], Ids(#{redact_group => model})),
    ?assertEqual([C], Ids(#{redact_group => network})),
    ?assertEqual([C, B], Ids(#{credential => <<"c2">>})),
    ?assertEqual([B, A], Ids(#{key_id => <<"k1">>})),
    %% 总览：出自小时汇总
    S = lg_store_redact:summary(#{from => Now - 3 * ?DAY, to => Now + 1}),
    ?assertMatch(#{total := 4, requests := 3, warned := 1,
                   by_type := #{<<"EMAIL">> := 2, <<"API_KEY">> := 1, <<"PERSON">> := 1},
                   by_warned := #{<<"IP">> := 1},
                   by_source := #{<<"rule">> := 3, <<"model">> := 1}}, S),
    ?assertEqual(2, length(maps:get(by_day, S))),
    ?assertEqual(#{top => [#{id => <<"k1">>, total => 4}], other => 0}, maps:get(by_key, S)),
    ?assertEqual(lists:sort([#{id => <<"c1">>, total => 2}, #{id => <<"c2">>, total => 2}]),
                 lists:sort(maps:get(top, maps:get(by_credential, S)))),
    %% 时间段只含今天
    ?assertMatch(#{total := 2, requests := 2}, lg_store_redact:summary(#{from => Now - 3600000, to => Now + 1})),
    %% 脱敏计数不出现在 /api/usage 的行里（元组键被滤掉）
    [Row] = lg_store:usage(#{from => Now - 3 * ?DAY, to => Now + 1}),
    ?assertEqual([], [K || K <- maps:keys(Row), is_tuple(K)]).

values_by_digest() ->
    Now = lg_time:now_ms(),
    ok = lg_store_redact:record_values([{<<"API_KEY">>, ?SK}, {<<"EMAIL">>, <<"zhang.san@corp.cn">>}],
                                       #{ts => Now - 5000, key_id => <<"k1">>, credential => <<"c1">>}),
    ok = lg_store_redact:record_values([{<<"API_KEY">>, ?SK}, {<<"PERSON">>, <<"王建国"/utf8>>}],
                                       #{ts => Now, key_id => <<"k2">>, credential => <<"c2">>}),
    #{items := Items, next_cursor := null} = lg_store_redact:values(#{}),
    %% 最近出现的在前；同一个值合成一行：次数相加、首次取最早、最近一次的 Key / 上游取新的
    ByKind = maps:from_list([{K, I} || #{kind := K} = I <- Items]),
    ?assertMatch(#{kind := <<"API_KEY">>, head := <<"sk-l">>, len := 29, count := 2, first_ts := F, last_ts := Now,
                   key_id := <<"k2">>, credential := <<"c2">>} when F =:= Now - 5000, maps:get(<<"API_KEY">>, ByKind)),
    ?assertMatch(#{kind := <<"EMAIL">>, head := <<"z">>, count := 1}, lists:last(Items)),
    [#{kind := K2, head := H2}] = [I || #{kind := <<"PERSON">>} = I <- Items],
    ?assertEqual({<<"PERSON">>, <<"王"/utf8>>}, {K2, H2}),
    %% 不存原值
    Raw = term_to_binary(Items),
    ?assertEqual(nomatch, binary:match(Raw, ?SK)),
    ?assertEqual(nomatch, binary:match(Raw, <<"zhang.san">>)),
    %% 筛选与分页
    ?assertMatch(#{items := [#{kind := <<"EMAIL">>}]}, lg_store_redact:values(#{kind => <<"EMAIL">>})),
    ?assertMatch(#{items := [#{kind := <<"API_KEY">>}]}, lg_store_redact:values(#{q => <<"SK-">>})),
    #{items := [P1], next_cursor := Cur} = lg_store_redact:values(#{limit => 1}),
    #{items := [P2], next_cursor := Cur2} = lg_store_redact:values(#{limit => 1, cursor => Cur}),
    #{items := [P3], next_cursor := null} = lg_store_redact:values(#{limit => 1, cursor => Cur2}),
    ?assertEqual(Items, [P1, P2, P3]),
    %% 这段时间出现过的不同的值
    ?assertMatch(#{values := 3}, lg_store_redact:summary(#{from => Now - 60000, to => Now + 1})),
    ?assertMatch(#{values := 0}, lg_store_redact:summary(#{from => Now - 3 * ?DAY, to => Now - 2 * ?DAY})).

values_retention_and_cap() ->
    Now = lg_time:now_ms(),
    ok = lg_store_redact:record_values([{<<"EMAIL">>, <<"old@corp.cn">>}], #{ts => Now - 40 * ?DAY}),
    ok = lg_store_redact:record_values([{<<"EMAIL">>, <<"new@corp.cn">>}], #{ts => Now}),
    ok = lg_config:set(log_retention_days, 30),
    ok = lg_store:flush(),
    try
        #{redact_values := 1} = lg_store_janitor:run(),
        ?assertMatch(#{items := [#{head := <<"n">>}]}, lg_store_redact:values(#{}))
    after
        lg_config:unset(log_retention_days)
    end,
    %% 条数上限：留最近出现的
    meck:new(lg_store_redact, [passthrough]),
    try
        meck:expect(lg_store_redact, max_values, fun() -> 2 end),
        ok = lg_store_redact:record_values([{<<"EMAIL">>, <<"a@corp.cn">>}], #{ts => Now + 1}),
        ok = lg_store_redact:record_values([{<<"EMAIL">>, <<"b@corp.cn">>}], #{ts => Now + 2}),
        ok = lg_store:flush(),
        #{redact_over_limit := 1} = lg_store_janitor:run(),
        ?assertMatch(#{items := [#{head := <<"b">>}, #{head := <<"a">>}]}, lg_store_redact:values(#{}))
    after
        meck:unload(lg_store_redact)
    end.
