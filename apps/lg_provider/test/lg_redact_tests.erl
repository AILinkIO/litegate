-module(lg_redact_tests).

-include_lib("eunit/include/eunit.hrl").

-define(SK, <<"sk-abcdefghijklmnopqrstuvwxyz0123">>).
-define(GH, <<"ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef1234">>).

%% 按设置生成识别引擎（不碰运行参数）
eng() -> eng(#{}).
eng(Cfg) ->
    {ok, C} = lg_redact_cfg:validate(Cfg),
    lg_redact_cfg:engine(C).

corp() ->
    #{<<"custom_types">> => [#{<<"code">> => <<"CORP">>, <<"name">> => <<"内部编号"/utf8>>,
                               <<"regex">> => [#{<<"pattern">> => <<"corp-[0-9]{6}">>}]}]}.

scan_test() ->
    E = eng((corp())#{<<"types">> => #{<<"PHONE">> => #{<<"enabled">> => false}}}),
    Body = #{<<"model">> => <<"m">>,
             <<"messages">> => [#{<<"role">> => <<"user">>,
                                  <<"content">> => <<"key ", ?SK/binary, " and ", ?GH/binary, " again ", ?SK/binary,
                                                     " corp-123456 phone 13812345678">>}]},
    {B, Map, Stats} = lg_redact:scan(Body, E),
    [#{<<"content">> := C}] = maps:get(<<"messages">>, B),
    %% 占位符按类型命名，编号在各类型间共用；PHONE 关着不遮
    ?assertEqual(<<"key [[LG_API_KEY_1]] and [[LG_API_KEY_2]] again [[LG_API_KEY_1]] [[LG_CORP_3]] phone 13812345678">>, C),
    ?assertEqual(?SK, maps:get(<<"[[LG_API_KEY_1]]">>, Map)),
    ?assertEqual(3, map_size(Map)),
    ?assertEqual(<<"m">>, maps:get(<<"model">>, B)),
    ?assertEqual(#{<<"API_KEY">> => 3, <<"CORP">> => 1}, maps:get(types, Stats)),
    ?assertEqual(#{rule => 3, custom => 1}, maps:get(sources, Stats)).

pii_defaults_test() ->
    {B, _, _} = lg_redact:scan(<<"tel 13812345678 card 4111111111111111 bad 4111111111111112 mail zhang.san@corp.cn">>, eng()),
    ?assertEqual(<<"tel [[LG_PHONE_1]] card [[LG_BANK_CARD_2]] bad 4111111111111112 mail [[LG_EMAIL_3]]">>, B).

group_switch_test() ->
    E = eng(#{<<"groups">> => #{<<"pii">> => false}}),
    {B, _, _} = lg_redact:scan(<<"tel 13812345678 key ", ?SK/binary>>, E),
    ?assertEqual(<<"tel 13812345678 key [[LG_API_KEY_1]]">>, B).

actions_test() ->
    E = eng(#{<<"types">> => #{<<"EMAIL">> => #{<<"action">> => <<"warn">>},
                               <<"API_KEY">> => #{<<"action">> => <<"block">>}}}),
    {B, Map, Stats} = lg_redact:scan(<<"mail a@corp.cn key ", ?SK/binary>>, E),
    %% warn：原样留、只计数；block：遮掉并记进 blocked（调用方据此拦下）
    ?assertEqual(<<"mail a@corp.cn key [[LG_API_KEY_1]]">>, B),
    ?assertEqual(1, map_size(Map)),
    ?assertEqual(#{<<"EMAIL">> => 1}, maps:get(warned, Stats)),
    ?assertEqual(#{<<"API_KEY">> => 1}, maps:get(blocked, Stats)).

never_and_words_test() ->
    E = eng(#{<<"never">> => [<<"hi@corp.cn">>, ?SK],
              <<"words">> => [#{<<"text">> => <<"青鸾"/utf8>>}, #{<<"text">> => <<"王小明"/utf8>>, <<"type">> => <<"PERSON">>}]}),
    {B, _, _} = lg_redact:scan(<<"hi@corp.cn boss@corp.cn 青鸾项目 王小明 "/utf8, ?SK/binary>>, E),
    %% 从不脱敏放过 hi@corp.cn，但放不过 API Key 形状的值
    ?assertEqual(<<"hi@corp.cn [[LG_EMAIL_1]] [[LG_WORD_2]]项目 [[LG_PERSON_3]] [[LG_API_KEY_4]]"/utf8>>, B).

extra_keys_test() ->
    Lgk = <<"lgk-abcdefghijklmnopqrstuvwx">>,
    Ghs = <<"ghs_ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef1234">>,
    {B, _, _} = lg_redact:scan(<<Lgk/binary, " ", Ghs/binary>>, eng()),
    ?assertEqual(<<"[[LG_API_KEY_1]] [[LG_API_KEY_2]]">>, B).

cue_custom_type_test() ->
    E = eng(#{<<"custom_types">> => [#{<<"code">> => <<"EMPLOYEE_ID">>, <<"name">> => <<"工号"/utf8>>,
                                       <<"cues">> => #{<<"words">> => [<<"工号"/utf8>>, <<"Employee ID">>],
                                                       <<"value">> => <<"alnum">>, <<"min">> => 4, <<"max">> => 12},
                                       <<"samples">> => [<<"工号：A10293"/utf8>>]}]}),
    {B, _, _} = lg_redact:scan(<<"我的工号：A10293，Employee ID B20001"/utf8>>, E),
    ?assertEqual(<<"我的工号：[[LG_EMPLOYEE_ID_1]]，Employee ID [[LG_EMPLOYEE_ID_2]]"/utf8>>, B).

existing_placeholder_untouched_test() ->
    {B, Map, _} = lg_redact:scan(<<"see [[LG_EMAIL_9]] and a@corp.cn">>, eng()),
    ?assertEqual(<<"see [[LG_EMAIL_9]] and [[LG_EMAIL_1]]">>, B),
    ?assertEqual(1, map_size(Map)).

shape_test() ->
    E = eng(#{<<"types">> => #{<<"API_KEY">> => #{<<"format">> => <<"shape">>}}}),
    Body = #{<<"model">> => <<"m">>, <<"messages">> => [#{<<"role">> => <<"user">>, <<"content">> => <<"key ", ?SK/binary>>}]},
    {B, Map, Stats} = lg_redact:scan(Body, E, [], <<"key-a">>),
    [Fake] = maps:keys(Map),
    ?assert(byte_size(Fake) =:= byte_size(?SK)),
    ?assertMatch(<<"sk-", _/binary>>, Fake),
    ?assertNotEqual(Fake, ?SK),
    ?assertEqual(#{<<"API_KEY">> => 1}, maps:get(shaped, Stats)),
    {B2, Map2, _} = lg_redact:scan(Body, E, [], <<"key-a">>),
    ?assertEqual(B, B2),
    ?assertEqual(Map, Map2),
    {B3, Map3, _} = lg_redact:scan(Body, E, [], <<"key-b">>),
    ?assertNotEqual(B, B3),
    ?assertNotEqual(Map, Map3),
    Restored = lg_redact:restore_json(B, Map),
    [#{<<"content">> := RC}] = maps:get(<<"messages">>, Restored),
    ?assertEqual(<<"key ", ?SK/binary>>, RC).

shape_fallback_test() ->
    E = eng(#{<<"types">> => #{<<"API_KEY">> => #{<<"format">> => <<"shape">>}}}),
    {_, InitialMap, _} = lg_redact:scan(<<"key ", ?SK/binary>>, E, [], <<"key-a">>),
    [Fake] = maps:keys(InitialMap),
    Body = #{<<"seen">> => Fake, <<"messages">> => [#{<<"role">> => <<"user">>, <<"content">> => <<"key ", ?SK/binary>>}]},
    {B, Map, Stats} = lg_redact:scan(Body, E, [], <<"key-a">>),
    ?assertMatch([#{<<"content">> := <<"key [[LG_API_KEY_1]]">>}], maps:get(<<"messages">>, B)),
    %% 原值退回占位符；已出现在请求体里的替身本身也是一个 API Key 命中，也要遮掉
    ?assertEqual(2, map_size(Map)),
    ?assertEqual(1, maps:get(fallback, Stats)).

shape_private_key_json_stream_test() ->
    %% PEM 含换行：JSON 工具参数里还原时要用转义后的替身 → 转义后的原值；
    %% SSE 里的每帧 JSON 必须是合法 UTF-8，这里按代码点边界切分，仍能覆盖末尾替身真前缀的扣留
    E = eng(#{<<"types">> => #{<<"PRIVATE_KEY">> => #{<<"format">> => <<"shape">>}}}),
    Pem = <<"-----BEGIN PRIVATE KEY-----\nabc123\n-----END PRIVATE KEY-----\n">>,
    {_, Map, Stats} = lg_redact:scan(#{<<"messages">> => [#{<<"role">> => <<"user">>, <<"content">> => Pem}]},
                                     E, [], <<"preview">>),
    ?assertEqual(#{<<"PRIVATE_KEY">> => 1}, maps:get(shaped, Stats)),
    [Fake] = maps:keys(Map),
    Original = maps:get(Fake, Map),
    %% 规则去掉末尾换行，但 PEM 内部的换行保留在替身里
    ?assertEqual(byte_size(Original), byte_size(Fake)),
    ?assertNotEqual(nomatch, binary:match(Fake, <<"\n">>)),
    Args = iolist_to_binary(json:encode(#{<<"p">> => Fake})),
    #{<<"arguments">> := RestoredArgs} = lg_redact:restore_json(#{<<"arguments">> => Args}, Map),
    #{<<"p">> := Original} = json:decode(RestoredArgs),
    ?assertNotEqual(Pem, Original),
    Text = <<"a ", Fake/binary, " 中文"/utf8>>,
    Want = <<"a ", Original/binary, " 中文"/utf8>>,
    [begin
         Frames = [chunk(#{<<"content">> => P}, null) || P <- split_utf8_every(Text, N)]
             ++ [chunk(#{}, <<"stop">>), <<"data: [DONE]\n\n">>],
         ?assertEqual(Want, collect_openai(Frames, Map))
     end || N <- lists:seq(1, length(unicode:characters_to_list(Text)))].

shape_same_value_cross_turn_test() ->
    E = eng(#{<<"types">> => #{<<"API_KEY">> => #{<<"format">> => <<"shape">>}}}),
    %% 客户端每轮重发历史；同一个值在同一个请求里重复出现也只生成一个替身，两次脱敏逐字节相同
    Body = #{<<"messages">> => [#{<<"role">> => <<"user">>,
                                  <<"content">> => <<"key ", ?SK/binary, " and again ", ?SK/binary>>}]},
    %% 同 Key 再脱敏必须逐字节相同
    {_, Map, _} = lg_redact:scan(Body, E, [], <<"key-a">>),
    Turn2 = Body,
    {_, Map2, _} = lg_redact:scan(Turn2, E, [], <<"key-a">>),
    ?assertEqual(Map, Map2).

preview_test() ->
    E = eng(#{<<"types">> => #{<<"EMAIL">> => #{<<"action">> => <<"warn">>}}}),
    #{segments := Segs, masked := M, restored := R} = lg_redact:preview(<<"key ", ?SK/binary, " mail a@corp.cn.">>, E, []),
    ?assertEqual([#{text => <<"key ">>},
                  #{text => ?SK, kind => <<"API_KEY">>, source => rule, action => mask,
                    placeholder => <<"[[LG_API_KEY_1]]">>, format => <<"placeholder">>},
                  #{text => <<" mail ">>},
                  #{text => <<"a@corp.cn">>, kind => <<"EMAIL">>, source => rule, action => warn,
                    placeholder => null, format => <<"placeholder">>},
                  #{text => <<".">>}], Segs),
    ?assertEqual(<<"key [[LG_API_KEY_1]] mail a@corp.cn.">>, M),
    ?assertEqual(<<"key ", ?SK/binary, " mail a@corp.cn.">>, R).

signed_content_untouched_test() ->
    Thinking = #{<<"type">> => <<"thinking">>, <<"thinking">> => <<"uses ", ?SK/binary>>, <<"signature">> => <<"sig">>},
    Body = #{<<"messages">> => [#{<<"role">> => <<"assistant">>,
                                  <<"content">> => [Thinking, #{<<"type">> => <<"text">>, <<"text">> => ?SK}]}],
             <<"input">> => [#{<<"type">> => <<"reasoning">>, <<"encrypted_content">> => ?SK}],
             <<"image">> => <<"data:image/png;base64,", ?SK/binary>>},
    {B, _, _} = lg_redact:scan(Body, eng()),
    [#{<<"content">> := [T1, T2]}] = maps:get(<<"messages">>, B),
    ?assertEqual(Thinking, T1),
    ?assertEqual(<<"[[LG_API_KEY_1]]">>, maps:get(<<"text">>, T2)),
    ?assertEqual([#{<<"type">> => <<"reasoning">>, <<"encrypted_content">> => ?SK}], maps:get(<<"input">>, B)),
    ?assertEqual(maps:get(<<"image">>, Body), maps:get(<<"image">>, B)).

restore_json_test() ->
    Map = #{<<"[[LG_SECRET_1]]">> => <<"a\"b\nc">>},
    J = #{<<"content">> => [#{<<"type">> => <<"text">>, <<"text">> => <<"x [[LG_SECRET_1]]">>},
                            #{<<"type">> => <<"thinking">>, <<"thinking">> => <<"[[LG_SECRET_1]]">>}],
          <<"tool_calls">> => [#{<<"function">> => #{<<"arguments">> => <<"{\"k\":\"[[LG_SECRET_1]]\"}">>}}]},
    #{<<"content">> := [#{<<"text">> := T}, Th], <<"tool_calls">> := [#{<<"function">> := #{<<"arguments">> := A}}]} =
        lg_redact:restore_json(J, Map),
    ?assertEqual(<<"x a\"b\nc">>, T),
    ?assertEqual(<<"[[LG_SECRET_1]]">>, maps:get(<<"thinking">>, Th)),
    ?assertEqual(#{<<"k">> => <<"a\"b\nc">>}, json:decode(A)).

%% 把一段文字按任意位置切开，逐片经过流式还原，拼起来应等于整体还原
openai_stream_split_test() ->
    Map = #{<<"[[LG_SECRET_1]]">> => ?SK, <<"[[LG_SECRET_12]]">> => ?GH},
    Text = <<"a [[LG_SECRET_1]] b [[LG_SECRET_12]] c [[ not [[LG_SECRET_ x [">>,
    Want = <<"a ", ?SK/binary, " b ", ?GH/binary, " c [[ not [[LG_SECRET_ x [">>,
    [begin
         Parts = split_every(Text, N),
         Frames = [chunk(#{<<"content">> => P}, null) || P <- Parts] ++ [chunk(#{}, <<"stop">>), <<"data: [DONE]\n\n">>],
         ?assertEqual(Want, collect_openai(Frames, Map))
     end || N <- lists:seq(1, 20)].

openai_stream_tail_flushed_on_done_test() ->
    Map = #{<<"[[LG_SECRET_1]]">> => ?SK},
    Frames = [chunk(#{<<"content">> => <<"end [[LG_SEC">>}, null), <<"data: [DONE]\n\n">>],
    ?assertEqual(<<"end [[LG_SEC">>, collect_openai(Frames, Map)).

openai_tool_arguments_test() ->
    Map = #{<<"[[LG_SECRET_1]]">> => <<"line1\nline2">>},
    Parts = [<<"{\"k\":\"[[LG_">>, <<"SECRET_1]]\"}">>],
    Frames = [chunk(#{<<"tool_calls">> => [#{<<"index">> => 0, <<"function">> => #{<<"arguments">> => P}}]}, null)
              || P <- Parts] ++ [chunk(#{}, <<"tool_calls">>)],
    {Out, _} = lists:mapfoldl(fun(F, S) -> lg_redact:stream_frames(F, S) end, lg_redact:stream_new(openai, Map), Frames),
    Args = iolist_to_binary([A || J <- events(Out), #{<<"choices">> := [#{<<"delta">> := #{<<"tool_calls">> := TCs}}]} <- [J],
                                  #{<<"function">> := #{<<"arguments">> := A}} <- TCs]),
    ?assertEqual(#{<<"k">> => <<"line1\nline2">>}, json:decode(Args)).

anthropic_stream_test() ->
    Map = #{<<"[[LG_SECRET_1]]">> => ?SK},
    Ev = fun(J) -> lg_sse:encode(maps:get(<<"type">>, J), json:encode(J)) end,
    Frames = [Ev(#{<<"type">> => <<"content_block_start">>, <<"index">> => 0,
                   <<"content_block">> => #{<<"type">> => <<"thinking">>, <<"thinking">> => <<>>}}),
              Ev(#{<<"type">> => <<"content_block_delta">>, <<"index">> => 0,
                   <<"delta">> => #{<<"type">> => <<"thinking_delta">>, <<"thinking">> => <<"[[LG_SECRET_1]]">>}}),
              Ev(#{<<"type">> => <<"content_block_stop">>, <<"index">> => 0}),
              Ev(#{<<"type">> => <<"content_block_start">>, <<"index">> => 1,
                   <<"content_block">> => #{<<"type">> => <<"text">>, <<"text">> => <<>>}}),
              Ev(#{<<"type">> => <<"content_block_delta">>, <<"index">> => 1,
                   <<"delta">> => #{<<"type">> => <<"text_delta">>, <<"text">> => <<"key [[LG_SECRET">>}}),
              Ev(#{<<"type">> => <<"content_block_delta">>, <<"index">> => 1,
                   <<"delta">> => #{<<"type">> => <<"text_delta">>, <<"text">> => <<"_1]] tail [[">>}}),
              Ev(#{<<"type">> => <<"content_block_stop">>, <<"index">> => 1})],
    {Out, _} = lists:mapfoldl(fun(F, S) -> lg_redact:stream_frames(F, S) end, lg_redact:stream_new(anthropic, Map), Frames),
    Js = events(Out),
    Text = iolist_to_binary([T || #{<<"delta">> := #{<<"type">> := <<"text_delta">>, <<"text">> := T}} <- Js]),
    Think = iolist_to_binary([T || #{<<"delta">> := #{<<"type">> := <<"thinking_delta">>, <<"thinking">> := T}} <- Js]),
    ?assertEqual(<<"key ", ?SK/binary, " tail [[">>, Text),
    ?assertEqual(<<"[[LG_SECRET_1]]">>, Think),
    %% 补发的分片在 content_block_stop 之前
    ?assertMatch(#{<<"type">> := <<"content_block_stop">>, <<"index">> := 1}, lists:last(Js)).

responses_stream_test() ->
    Map = #{<<"[[LG_SECRET_1]]">> => ?SK},
    Ev = fun(J) -> lg_sse:encode(maps:get(<<"type">>, J), json:encode(J)) end,
    D = fun(T) -> Ev(#{<<"type">> => <<"response.output_text.delta">>, <<"item_id">> => <<"m1">>,
                       <<"output_index">> => 0, <<"content_index">> => 0, <<"delta">> => T}) end,
    Frames = [D(<<"a [[LG_">>), D(<<"SECRET_1]] [[LG">>),
              Ev(#{<<"type">> => <<"response.output_text.done">>, <<"item_id">> => <<"m1">>, <<"output_index">> => 0,
                   <<"content_index">> => 0, <<"text">> => <<"a [[LG_SECRET_1]] [[LG">>})],
    {Out, _} = lists:mapfoldl(fun(F, S) -> lg_redact:stream_frames(F, S) end, lg_redact:stream_new(responses, Map), Frames),
    Js = events(Out),
    Deltas = iolist_to_binary([T || #{<<"type">> := <<"response.output_text.delta">>, <<"delta">> := T} <- Js]),
    ?assertEqual(<<"a ", ?SK/binary, " [[LG">>, Deltas),
    ?assertMatch(#{<<"type">> := <<"response.output_text.done">>}, lists:last(Js)),
    ?assertEqual(<<"a ", ?SK/binary, " [[LG">>, maps:get(<<"text">>, lists:last(Js))).

no_placeholder_passthrough_test() ->
    Map = #{<<"[[LG_SECRET_1]]">> => ?SK},
    F = chunk(#{<<"content">> => <<"plain text">>}, null),
    {Out, _} = lg_redact:stream_frames(F, lg_redact:stream_new(openai, Map)),
    ?assertEqual(iolist_to_binary(F), iolist_to_binary(Out)).

validate_test() ->
    ?assertEqual(ok, lg_redact:validate(redact_rules, <<"[{\"name\":\"a\",\"pattern\":\"x+\"}]">>)),
    ?assertMatch({error, _}, lg_redact:validate(redact_rules, <<"[{\"name\":\"a\",\"pattern\":\"(\"}]">>)),
    ?assertMatch({error, _}, lg_redact:validate(redact_rules, <<"{}">>)),
    ?assertEqual(ok, lg_redact:validate(redact_pii, <<"phone, id_card">>)),
    ?assertMatch({error, _}, lg_redact:validate(redact_pii, <<"email">>)).

%%--------------------------------------------------------------------

chunk(Delta, Finish) ->
    lg_sse:encode(json:encode(#{<<"id">> => <<"c">>, <<"choices">> => [#{<<"index">> => 0, <<"delta">> => Delta,
                                                                        <<"finish_reason">> => Finish}]})).

split_every(B, N) when byte_size(B) =< N -> [B];
split_every(B, N) -> <<H:N/binary, T/binary>> = B, [H | split_every(T, N)].

split_utf8_every(B, N) ->
    Chars = unicode:characters_to_list(B),
    Groups = [lists:sublist(Chars, I, N) || I <- lists:seq(1, length(Chars), N)],
    [unicode:characters_to_binary(G) || G <- Groups, G =/= []].

collect_openai(Frames, Map) ->
    {Out, _} = lists:mapfoldl(fun(F, S) -> lg_redact:stream_frames(F, S) end, lg_redact:stream_new(openai, Map), Frames),
    iolist_to_binary([C || #{<<"choices">> := Cs} <- events(Out), #{<<"delta">> := #{<<"content">> := C}} <- Cs]).

events(Out) ->
    {Evs, _} = lg_sse:parse(iolist_to_binary(Out)),
    [J || #{data := D} <- Evs, D =/= <<"[DONE]">>, J <- [json:decode(D)]].

redact_ner_on_fail_validate_test_() ->
    [?_assertEqual(ok, lg_redact:validate(redact_ner_on_fail, <<"rules">>)),
     ?_assertEqual(ok, lg_redact:validate(redact_ner_on_fail, <<"block">>)),
     ?_assertMatch({error, _}, lg_redact:validate(redact_ner_on_fail, <<"wait">>))].

%%====================================================================
%% 小模型认出的实体（字面规则、带类型的占位符）
%%====================================================================

entities_mask_everywhere_test() ->
    Ents = [{<<"PERSON">>, <<"王建国"/utf8>>}, {<<"ADDRESS">>, <<"北京市朝阳区建国路88号"/utf8>>},
            {<<"PERSON">>, <<"王"/utf8>>}],                       %% 单字丢掉
    Body = #{<<"messages">> => [#{<<"role">> => <<"system">>, <<"content">> => <<"客户王建国的资料"/utf8>>},
                                #{<<"role">> => <<"user">>,
                                  <<"content">> => <<"王建国住在北京市朝阳区建国路88号，key "/utf8, ?SK/binary>>}]},
    {B, Map, Stats} = lg_redact:scan(Body, eng(), Ents),
    [#{<<"content">> := Sys}, #{<<"content">> := User}] = maps:get(<<"messages">>, B),
    %% 编号按出现顺序、在各类型间共用；同一个值同一个占位符（系统提示里的也换掉）
    ?assertEqual(<<"客户[[LG_PERSON_1]]的资料"/utf8>>, Sys),
    ?assertEqual(<<"[[LG_PERSON_1]]住在[[LG_ADDRESS_2]]，key [[LG_API_KEY_3]]"/utf8>>, User),
    ?assertEqual(<<"王建国"/utf8>>, maps:get(<<"[[LG_PERSON_1]]">>, Map)),
    ?assertEqual(3, maps:get(model, maps:get(sources, Stats))),   %% 按出现次数计
    %% 人名 / 地址关掉：模型给的实体也不用
    {B2, _, _} = lg_redact:scan(Body, eng(#{<<"types">> => #{<<"PERSON">> => #{<<"enabled">> => false}}}), Ents),
    [#{<<"content">> := Sys2}, _] = maps:get(<<"messages">>, B2),
    ?assertEqual(<<"客户王建国的资料"/utf8>>, Sys2).

rule_beats_entity_on_same_span_test() ->
    %% 模型把一个密钥也当成了人名：同位置同长度时内置规则优先
    {B, _, _} = lg_redact:scan(#{<<"t">> => ?SK}, eng(), [{<<"PERSON">>, ?SK}]),
    ?assertEqual(<<"[[LG_API_KEY_1]]">>, maps:get(<<"t">>, B)).

user_texts_test_() ->
    U = fun lg_redact:user_texts/2,
    [?_assertEqual([<<"a">>, <<"b">>],
                   U(openai, #{<<"messages">> => [#{<<"role">> => <<"system">>, <<"content">> => <<"s">>},
                                                  #{<<"role">> => <<"user">>, <<"content">> => <<"a">>},
                                                  #{<<"role">> => <<"assistant">>, <<"content">> => <<"x">>},
                                                  #{<<"role">> => <<"user">>,
                                                    <<"content">> => [#{<<"type">> => <<"text">>, <<"text">> => <<"b">>},
                                                                      #{<<"type">> => <<"image_url">>}]}]})),
     %% Anthropic 的 tool_result 块不算用户写的
     ?_assertEqual([<<"q">>],
                   U(anthropic, #{<<"messages">> => [#{<<"role">> => <<"user">>,
                                                       <<"content">> => [#{<<"type">> => <<"tool_result">>, <<"content">> => <<"out">>},
                                                                         #{<<"type">> => <<"text">>, <<"text">> => <<"q">>}]}]})),
     ?_assertEqual([<<"hi">>], U(responses, #{<<"input">> => <<"hi">>})),
     ?_assertEqual([<<"r">>],
                   U(responses, #{<<"input">> => [#{<<"type">> => <<"message">>, <<"role">> => <<"user">>,
                                                    <<"content">> => [#{<<"type">> => <<"input_text">>, <<"text">> => <<"r">>}]},
                                                  #{<<"type">> => <<"function_call_output">>, <<"output">> => <<"o">>}]})),
     ?_assertEqual([], U(openai, #{}))].

typed_placeholder_stream_split_test() ->
    Map = #{<<"[[LG_PERSON_1]]">> => <<"王建国"/utf8>>, <<"[[LG_ADDRESS_12]]">> => <<"建国路88号"/utf8>>,
            <<"[[LG_API_KEY_3]]">> => <<"sk-x">>, <<"[[LG_EMPLOYEE_ID2_104]]">> => <<"A10293">>},
    %% 按字节切：正文用 ASCII（还原出的值是中文）；类型名可长达 16 字、带 "_" 与数字
    Text = <<"to [[LG_PERSON_1]] at [[LG_ADDRESS_12]] key [[LG_API_KEY_3]] id [[LG_EMPLOYEE_ID2_104]] then [[LG_ x [[LGX [">>,
    Want = <<"to 王建国 at 建国路88号 key sk-x id A10293 then [[LG_ x [[LGX ["/utf8>>,
    [begin
         Parts = split_every(Text, N),
         Frames = [chunk(#{<<"content">> => P}, null) || P <- Parts] ++ [chunk(#{}, <<"stop">>), <<"data: [DONE]\n\n">>],
         ?assertEqual(Want, collect_openai(Frames, Map))
     end || N <- lists:seq(1, 30)].
