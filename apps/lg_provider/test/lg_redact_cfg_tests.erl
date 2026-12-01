-module(lg_redact_cfg_tests).

-include_lib("eunit/include/eunit.hrl").

-define(U(S), unicode:characters_to_binary(S)).

v(Cfg) -> lg_redact_cfg:validate(Cfg).

with_config(M, Fun) ->
    meck:new(lg_config, [passthrough]),
    meck:expect(lg_config, get, fun(K) -> case maps:find(K, M) of {ok, V} -> V; error -> meck:passthrough([K]) end end),
    try Fun() after meck:unload(lg_config) end.

legacy_params() ->
    #{redact_config => <<>>, redact_pii => <<"phone, id_card">>,
      redact_rules => <<"[{\"name\":\"corp\",\"pattern\":\"corp-[0-9]{6}\"},{\"name\":\"bad\",\"pattern\":\"(\"}]">>,
      redact_ner => true, redact_ner_timeout_ms => 1500, redact_ner_on_fail => <<"block">>}.

%%====================================================================
%% 缺省与校验
%%====================================================================

defaults_test() ->
    {ok, C} = v(#{}),
    ?assertMatch(#{<<"scope">> := <<"opt_in">>, <<"record">> := true, <<"types">> := #{}, <<"words">> := [],
                   <<"never">> := [], <<"custom_types">> := [],
                   <<"model">> := #{<<"enabled">> := true, <<"timeout_ms">> := 3000, <<"on_fail">> := <<"rules">>}}, C),
    ?assertEqual(#{<<"secret">> => true, <<"pii">> => true, <<"network">> => true, <<"custom">> => true},
                 maps:get(<<"groups">>, C)).

validation_errors_test_() ->
    E = fun(Cfg) -> {error, _} = v(Cfg) end,
    [?_test(E(#{<<"scope">> => <<"some">>})),
     ?_test(E(#{<<"types">> => #{<<"NOPE">> => #{}}})),
     ?_test(E(#{<<"types">> => #{<<"EMAIL">> => #{<<"action">> => <<"drop">>}}})),
     ?_test(E(#{<<"types">> => #{<<"EMAIL">> => #{<<"format">> => <<"shape">>}}})),
     ?_test(E(#{<<"types">> => #{<<"API_KEY">> => #{<<"format">> => <<"plain">>}}})),
     ?_test(E(#{<<"model">> => #{<<"timeout_ms">> => 50}})),
     ?_test(E(#{<<"words">> => [#{<<"text">> => <<"x">>, <<"type">> => <<"NOPE">>}]})),
     ?_test(E(#{<<"words">> => [#{<<"text">> => <<"  ">>}]})),
     %% 自定义类型：代码格式、与内置重名、重复、没有识别方式、正则写错 / 匹配空串、样例不命中
     ?_test(E(#{<<"custom_types">> => [#{<<"code">> => <<"lower">>, <<"regex">> => [#{<<"pattern">> => <<"x">>}]}]})),
     ?_test(E(#{<<"custom_types">> => [#{<<"code">> => <<"EMAIL">>, <<"regex">> => [#{<<"pattern">> => <<"x">>}]}]})),
     ?_test(E(#{<<"custom_types">> => [#{<<"code">> => <<"AB">>, <<"regex">> => [#{<<"pattern">> => <<"x">>}]},
                                       #{<<"code">> => <<"AB">>, <<"regex">> => [#{<<"pattern">> => <<"y">>}]}]})),
     ?_test(E(#{<<"custom_types">> => [#{<<"code">> => <<"AB">>}]})),
     ?_test(E(#{<<"custom_types">> => [#{<<"code">> => <<"AB">>, <<"regex">> => [#{<<"pattern">> => <<"(">>}]}]})),
     ?_test(E(#{<<"custom_types">> => [#{<<"code">> => <<"AB">>, <<"regex">> => [#{<<"pattern">> => <<"x*">>}]}]})),
     ?_test(E(#{<<"custom_types">> => [#{<<"code">> => <<"AB">>, <<"regex">> => [#{<<"pattern">> => <<"x+">>, <<"group">> => 1}]}]})),
     ?_test(E(#{<<"custom_types">> => [#{<<"code">> => <<"AB">>, <<"regex">> => [#{<<"pattern">> => <<"x+">>}],
                                         <<"samples">> => [<<"no match here">>]}]})),
     ?_test(E(#{<<"custom_types">> => [#{<<"code">> => <<"AB">>, <<"cues">> => #{<<"words">> => [], <<"value">> => <<"word">>}}]})),
     ?_test(E(#{<<"custom_types">> => [#{<<"code">> => <<"AB">>,
                                         <<"cues">> => #{<<"words">> => [<<"x">>], <<"value">> => <<"regex">>}}]}))].

custom_type_ok_test() ->
    {ok, C} = v(#{<<"custom_types">> => [#{<<"code">> => <<"EMPLOYEE_ID">>, <<"name">> => ?U("工号"),
                                          <<"cues">> => #{<<"words">> => [?U("工号")], <<"value">> => <<"alnum">>},
                                          <<"words">> => [#{<<"text">> => <<"E-0001">>}],
                                          <<"samples">> => [?U("工号：A10293"), <<"id E-0001">>]}]}),
    [CT] = maps:get(<<"custom_types">>, C),
    ?assertMatch(#{<<"enabled">> := true, <<"action">> := <<"mask">>, <<"regex">> := [],
                   <<"cues">> := #{<<"min">> := 2, <<"max">> := 64, <<"pattern">> := null}}, CT),
    %% 自定义类型的代码可以当脱敏词的类型、也可以在 types 里覆盖
    ?assertMatch({ok, _}, v(#{<<"custom_types">> => [CT],
                              <<"words">> => [#{<<"text">> => <<"x">>, <<"type">> => <<"EMPLOYEE_ID">>}],
                              <<"types">> => #{<<"EMPLOYEE_ID">> => #{<<"action">> => <<"warn">>}}})).

%%====================================================================
%% 类型与引擎
%%====================================================================

types_test() ->
    {ok, C} = v(#{<<"groups">> => #{<<"network">> => false},
                  <<"types">> => #{<<"IP">> => #{<<"enabled">> => true, <<"action">> => <<"warn">>}}}),
    T = maps:from_list([{K, X} || #{kind := K} = X <- lg_redact_cfg:types(C)]),
    ?assertEqual(23, map_size(T)),                            %% 22 个内置类型 + WORD（没有自定义类型）
    #{<<"IP">> := Ip, <<"EMAIL">> := Email, <<"HOME_USER">> := Home} = T,
    %% IP 自己开着、动作 warn，但所在的 network 组关着 ⇒ 不生效
    ?assertMatch(#{enabled := true, effective := false, action := <<"warn">>, format := <<"placeholder">>,
                   shape := false}, Ip),
    ?assertMatch(#{enabled := true, effective := true, action := <<"mask">>, format := <<"placeholder">>,
                   shape := false}, Email),
    ?assertMatch(#{enabled := false}, Home).

engine_test() ->
    {ok, C} = v(#{<<"scope">> => <<"all">>,
                  <<"types">> => #{<<"ADDRESS">> => #{<<"enabled">> => false}},
                  <<"model">> => #{<<"timeout_ms">> => 2500, <<"on_fail">> => <<"block">>}}),
    E = lg_redact_cfg:engine(C),
    ?assertMatch(#{scope := all, zhname := true, ner_kinds := [<<"PERSON">>],
                   model := #{enabled := true, timeout_ms := 2500, on_fail := block}}, E),
    #{enabled := En} = E,
    ?assertEqual(true, maps:get(<<"EMAIL">>, En)),
    ?assertEqual(false, maps:get(<<"IP">>, En)),
    ?assertNot(maps:is_key(<<"WORD">>, En)).

format_test() ->
    {ok, C} = v(#{<<"types">> => #{<<"API_KEY">> => #{<<"format">> => <<"shape">>}},
                  <<"custom_types">> => [#{<<"code">> => <<"TOKEN">>, <<"format">> => <<"shape">>,
                                           <<"regex">> => [#{<<"pattern">> => <<"tk_[A-Za-z0-9]{8}">>}]}]}),
    T = maps:from_list([{K, X} || #{kind := K} = X <- lg_redact_cfg:types(C)]),
    ?assertMatch(#{format := <<"shape">>, shape := true}, maps:get(<<"API_KEY">>, T)),
    ?assertMatch(#{format := <<"shape">>, shape := true}, maps:get(<<"TOKEN">>, T)),
    E = lg_redact_cfg:engine(C),
    ?assertEqual(shape, maps:get(<<"API_KEY">>, maps:get(formats, E))),
    ?assertEqual(shape, maps:get(<<"TOKEN">>, maps:get(formats, E))).

%%====================================================================
%% 存取与旧参数
%%====================================================================

legacy_test() ->
    with_config(legacy_params(), fun() ->
        {legacy, C} = lg_redact_cfg:get(),
        #{<<"types">> := T, <<"model">> := M, <<"custom_types">> := [CT]} = C,
        %% redact_pii 列出的开、没列出的这三类关；写错的旧规则丢掉
        ?assertMatch(#{<<"PHONE">> := #{<<"enabled">> := true}, <<"ID_NUMBER">> := #{<<"enabled">> := true},
                       <<"BANK_CARD">> := #{<<"enabled">> := false}}, T),
        ?assertEqual(#{<<"enabled">> => true, <<"timeout_ms">> => 1500, <<"on_fail">> => <<"block">>}, M),
        ?assertMatch(#{<<"code">> := <<"CUSTOM_1">>, <<"name">> := <<"corp">>,
                       <<"regex">> := [#{<<"pattern">> := <<"corp-[0-9]{6}">>}]}, CT),
        %% 推导出的配置本身也能通过校验
        ?assertMatch({ok, _}, v(C))
    end).

saved_wins_test() ->
    {ok, Saved} = v(#{<<"scope">> => <<"all">>}),
    Json = iolist_to_binary(json:encode(Saved)),
    with_config((legacy_params())#{redact_config => Json}, fun() ->
        ?assertEqual({saved, Saved}, lg_redact_cfg:get())
    end),
    %% 存坏了 ⇒ 退回旧参数（并记日志），不让请求路径崩
    with_config((legacy_params())#{redact_config => <<"{\"scope\":\"nope\"}">>}, fun() ->
        ?assertMatch({legacy, _}, lg_redact_cfg:get())
    end).

save_test() ->
    meck:new(lg_config, [passthrough]),
    Self = self(),
    meck:expect(lg_config, set, fun(redact_config, V) -> Self ! {set, V}, ok end),
    try
        ?assertMatch({error, _}, lg_redact_cfg:save(#{<<"scope">> => <<"bad">>})),
        {ok, C} = lg_redact_cfg:save(#{<<"scope">> => <<"off">>}),
        receive {set, V} -> ?assertEqual(C, json:decode(V)) after 0 -> error(not_saved) end
    after
        meck:unload(lg_config)
    end.

validate_param_test() ->
    ?assertEqual(ok, lg_redact:validate(redact_config, <<>>)),
    ?assertEqual(ok, lg_redact:validate(redact_config, <<"{\"scope\":\"all\"}">>)),
    ?assertMatch({error, _}, lg_redact:validate(redact_config, <<"{\"scope\":\"x\"}">>)),
    ?assertMatch({error, _}, lg_redact:validate(redact_config, <<"[]">>)).

regex_checks_test() ->
    {ok, C} = v(#{<<"custom_types">> =>
                      [#{<<"code">> => <<"CARD_NO">>, <<"regex">> => [#{<<"pattern">> => <<"\\b\\d{16}\\b">>, <<"check">> => <<"luhn">>}],
                         <<"samples">> => [<<"card 4111111111111111">>]},
                       #{<<"code">> => <<"TICKET">>, <<"regex">> => [#{<<"pattern">> => <<"T-[A-Z0-9]+">>, <<"check">> => <<"length">>,
                                                                     <<"min">> => 5, <<"max">> => 8}],
                         <<"words">> => [#{<<"text">> => <<"T-X">>}]}]}),
    E = lg_redact_cfg:engine(C),
    Kinds = fun(T) -> [{K, binary:part(T, S, En - S)} || #{kind := K, start := S, 'end' := En} <- lg_redact_cfg:find_user(E, T)] end,
    ?assertEqual([{<<"CARD_NO">>, <<"4111111111111111">>}], Kinds(<<"4111111111111111 4111111111111112">>)),
    %% 长度校验只管正则命中；词表里的 T-X 不受影响
    ?assertEqual([{<<"TICKET">>, <<"T-ABC">>}], Kinds(<<"T-ABC T-ABCDEFGHI">>)),
    ?assertEqual([{<<"TICKET">>, <<"T-X">>}], Kinds(<<"see T-X">>)),
    %% 样例过不了校验 ⇒ 保存失败
    ?assertMatch({error, _}, v(#{<<"custom_types">> =>
                                     [#{<<"code">> => <<"CARD_NO">>, <<"regex">> => [#{<<"pattern">> => <<"\\d{16}">>, <<"check">> => <<"luhn">>}],
                                        <<"samples">> => [<<"4111111111111112">>]}]})).
