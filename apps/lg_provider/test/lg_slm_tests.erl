-module(lg_slm_tests).

-include_lib("eunit/include/eunit.hrl").

-define(IS, [<<"写代码"/utf8>>, <<"闲聊"/utf8>>]).

%% llama-server 的 logprobs 回复：第一个 token 的 top_logprobs
reply(Top) ->
    #{<<"choices">> => [#{<<"message">> => #{<<"content">> => <<"A">>},
                          <<"logprobs">> => #{<<"content">> =>
                                                  [#{<<"token">> => <<"A">>, <<"logprob">> => -0.1,
                                                     <<"top_logprobs">> => [#{<<"token">> => T, <<"logprob">> => math:log(P)}
                                                                            || {T, P} <- Top]}]}}]}.

labels_and_prompt_test() ->
    ?assertEqual([<<"A">>, <<"B">>, <<"C">>], lg_slm:labels(2)),
    [Sys, User] = lg_slm:prompt(?IS, <<"帮我写个排序"/utf8>>),
    ?assertEqual(<<"system">>, maps:get(<<"role">>, Sys)),
    C = maps:get(<<"content">>, User),
    ?assertMatch({_, _}, binary:match(C, <<"A. 写代码\nB. 闲聊\nC. 以上都不是"/utf8>>)),
    ?assertMatch({_, _}, binary:match(C, <<"帮我写个排序"/utf8>>)).

parse_test_() ->
    P = fun(Top, Min) -> lg_slm:parse(?IS, reply(Top), Min) end,
    [%% 选项之间归一化；同一字母的变体（前导空格、小写）合并；不是选项的 token 不算
     ?_assertEqual({ok, 1, <<"i1 0.80（i1 0.80 / i2 0.10 / other 0.10）"/utf8>>},
                   P([{<<"A">>, 0.6}, {<<" A">>, 0.2}, {<<"B">>, 0.1}, {<<"c">>, 0.1}, {<<"的"/utf8>>, 0.5}], 0.7)),
     ?_assertMatch({ok, 0, <<"i1 0.60", _/binary>>}, P([{<<"A">>, 0.6}, {<<"B">>, 0.3}, {<<"C">>, 0.1}], 0.7)),
     %% 选了「以上都不是」
     ?_assertMatch({ok, 0, <<"other 0.90", _/binary>>}, P([{<<"C">>, 0.9}, {<<"A">>, 0.1}], 0.5)),
     ?_assertEqual({error, <<"small model did not answer with an option letter">>}, P([{<<"好"/utf8>>, 0.9}], 0.5)),
     ?_assertEqual({error, <<"boom">>}, lg_slm:parse(?IS, #{<<"error">> => #{<<"message">> => <<"boom">>}}, 0.5)),
     ?_assertMatch({error, _}, lg_slm:parse(?IS, #{<<"choices">> => [#{<<"message">> => #{}}]}, 0.5))].

time_phrase_test_() ->
    [?_assert(lg_slm_ner:time_phrase(<<"明天下午"/utf8>>)),
     ?_assert(lg_slm_ner:time_phrase(<<"周三上午10点"/utf8>>)),
     ?_assertNot(lg_slm_ner:time_phrase(<<"王建国"/utf8>>)),
     ?_assertNot(lg_slm_ner:time_phrase(<<"明天见王总"/utf8>>))].

too_many_intents_test() ->
    ?assertMatch({error, <<"too many intents", _/binary>>},
                 lg_slm:classify([integer_to_binary(I) || I <- lists:seq(1, 26)], <<"x">>, 1000, 0.5)).

%%====================================================================
%% 经 lg_http 的调用（meck）
%%====================================================================

with_mocks(Url, Fun) -> with_mocks(Url, true, Fun).

with_mocks(Url, Enabled, Fun) ->
    meck:new(lg_config, [passthrough]),
    meck:new(lg_http, [passthrough]),
    meck:expect(lg_config, get, fun(slm_url) -> Url;
                                   (slm_enabled) -> Enabled;
                                   (slm_model) -> <<>>;
                                   (slm_min_prob) -> 0.7;
                                   (slm_concurrency) -> 2;
                                   (redact_ner) -> true;
                                   (redact_ner_timeout_ms) -> 2000;
                                   (K) -> meck:passthrough([K])
                                end),
    try Fun()
    after
        meck:unload(lg_http),
        meck:unload(lg_config)
    end.

classify_request_shape_test() ->
    with_mocks(<<"http://slm:4002/">>, fun() ->
        Self = self(),
        meck:expect(lg_http, request, fun(<<"POST">>, Url, _H, Body, Timeout, #{api := true}) ->
                                              Self ! {sent, Url, json:decode(iolist_to_binary(Body)), Timeout},
                                              {ok, 200, [], json:encode(reply([{<<"B">>, 0.95}, {<<"A">>, 0.05}]))}
                                      end),
        ?assertMatch({ok, 2, _}, lg_slm:classify(?IS, <<"今天天气不错"/utf8>>, 1500)),
        receive {sent, U, B, T} ->
            ?assertEqual(<<"http://slm:4002/v1/chat/completions">>, U),
            ?assertEqual(1500, T),
            ?assertMatch(#{<<"max_tokens">> := 1, <<"logprobs">> := true, <<"temperature">> := 0,
                           <<"chat_template_kwargs">> := #{<<"enable_thinking">> := false}}, B),
            ?assertNot(maps:is_key(<<"model">>, B))
        after 0 -> error(not_sent)
        end
    end).

classify_not_configured_test() ->
    with_mocks(<<>>, fun() ->
        ?assertMatch({error, <<"local small model disabled", _/binary>>}, lg_slm:classify(?IS, <<"x">>, 1000)),
        ?assertNot(lg_slm:enabled())
    end).

%% 开关关着：地址有值也不可用，不发任何请求
classify_disabled_test() ->
    with_mocks(<<"http://slm:4002">>, false, fun() ->
        meck:expect(lg_http, request, fun(_, _, _, _, _, _) -> error(must_not_call) end),
        ?assertNot(lg_slm:enabled()),
        ?assertNot(lg_slm_ner:active()),
        ?assertMatch({error, <<"local small model disabled", _/binary>>}, lg_slm:classify(?IS, <<"x">>, 1000))
    end).

classify_http_error_test() ->
    with_mocks(<<"http://slm:4002">>, fun() ->
        meck:expect(lg_http, request, fun(_, _, _, _, _, _) -> {error, {http_error, 503, [], <<"loading model">>}} end),
        ?assertEqual({error, <<"HTTP 503: loading model">>}, lg_slm:classify(?IS, <<"x">>, 1000))
    end).

%% 脱敏识别：lg_slm_ner 起 beamai_privacy_llama，经 lg_slm:ner_chat 发出（json_schema 约束）
ner_test() ->
    with_mocks(<<"http://slm:4002">>, fun() ->
        meck:expect(lg_http, request,
                    fun(<<"POST">>, _Url, _H, Body, _T, _O) ->
                            B = json:decode(iolist_to_binary(Body)),
                            #{<<"response_format">> := #{<<"type">> := <<"json_schema">>}} = B,
                            #{<<"content">> := Text} = lists:last(maps:get(<<"messages">>, B)),
                            Ents = case binary:match(Text, <<"王建国"/utf8>>) of
                                       nomatch -> [];
                                       _ -> [#{<<"text">> => <<"王建国"/utf8>>, <<"type">> => <<"PERSON">>}]
                                   end,
                            Content = iolist_to_binary(json:encode(#{<<"entities">> => Ents})),
                            {ok, 200, [], json:encode(#{<<"choices">> => [#{<<"message">> => #{<<"content">> => Content}}]})}
                    end),
        {ok, Pid} = lg_slm_ner:start_link(),
        unlink(Pid),
        try
            ?assert(lg_slm_ner:active()),
            ?assertEqual({ok, [{<<"PERSON">>, <<"王建国"/utf8>>}]},
                         lg_slm_ner:entities([<<"请把合同寄给王建国"/utf8>>, <<"好的"/utf8>>])),
            %% 服务出错 ⇒ {error, 原因}
            meck:expect(lg_http, request, fun(_, _, _, _, _, _) -> {error, econnrefused} end),
            ?assertMatch({error, <<_/binary>>}, lg_slm_ner:entities([<<"另一段新的文字"/utf8>>])),
            %% 到点没读完 ⇒ {error, {timeout, 段数}}（区别于「确实没有」）
            meck:expect(lg_http, request, fun(_, _, _, _, _, _) ->
                                                  timer:sleep(300),
                                                  {ok, 200, [], <<"{\"choices\":[{\"message\":{\"content\":\"{\\\"entities\\\":[]}\"}}]}">>}
                                          end),
            ?assertEqual({error, {timeout, 1}}, lg_slm_ner:entities([<<"第三段很慢的文字"/utf8>>], 50)),
            %% 后台续读完 ⇒ 再问命中缓存
            timer:sleep(400),
            ?assertEqual({ok, []}, lg_slm_ner:entities([<<"第三段很慢的文字"/utf8>>], 50))
        after
            exit(Pid, shutdown)
        end
    end).
