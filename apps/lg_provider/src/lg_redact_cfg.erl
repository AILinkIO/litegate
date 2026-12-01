%% @doc 脱敏设置（脱敏中心，designs/D08-redaction-center.md §3–§5）：结构化配置的校验 / 规范化、
%% 从旧运行参数推导、类型目录、编译好的识别引擎。
%%
%% 存处：运行参数 redact_config（JSON 串；随运行参数一起导出 / 导入 / 备份，也可用环境变量 LITEGATE_REDACT_CONFIG 给）。
%% 为空时由旧参数（redact_pii / redact_rules / redact_ner*）推导出等价配置（legacy），在控制台保存一次后才以 redact_config 为准。
%%
%% 配置（规范化后，键都是二进制）：
%%   scope        off | opt_in（Key / 路由选项 redact 开着的请求）| all（所有对话请求）
%%   record       脱敏记录（按值明细，P2）
%%   groups       #{secret, pii, network, custom => bool}：分组总开关
%%   types        #{类型代码 => #{enabled, action}}：逐类覆盖（没写的取目录缺省；action：mask | warn | block）
%%   model        #{enabled, timeout_ms, on_fail}：本地小模型识别人名 / 地址（还要 slm_enabled 开着）
%%   words        [#{text, type, ignore_case, whole_word}]：脱敏词（type 缺省 WORD = 自定义词）
%%   never        [值]：从不脱敏（整串，或带 * 通配）
%%   custom_types [#{code, name, enabled, action, regex => [#{pattern, group, check, min, max}],
%%                   cues => #{words, value, min, max, pattern} | null, words => [#{text, ignore_case, whole_word}], samples}]
-module(lg_redact_cfg).

-export([get/0, save/1, validate/1, legacy/0, catalog/0, types/1, engine/0, engine/1, find_user/2,
         custom_kind/1, max_custom_types/0, shapeable/0]).

-define(GROUPS, [<<"secret">>, <<"pii">>, <<"network">>, <<"custom">>]).
-define(ACTIONS, [<<"mask">>, <<"warn">>, <<"block">>]).
-define(SCOPES, [<<"off">>, <<"opt_in">>, <<"all">>]).
-define(FORMATS, [<<"placeholder">>, <<"shape">>]).
-define(SHAPEABLE, [<<"API_KEY">>, <<"JWT">>, <<"SECRET">>, <<"PASSWORD">>, <<"CRYPTO">>, <<"PRIVATE_KEY">>,
                    <<"BANK_CARD">>, <<"ID_NUMBER">>, <<"IBAN">>]).
-define(VALUES, [<<"digits">>, <<"alnum">>, <<"word">>, <<"until_punct">>, <<"regex">>]).
-define(WORD, <<"WORD">>).
-define(MAX_CUSTOM, 64).
-define(MAX_REGEX, 8).
-define(MAX_WORDS, 2000).
-define(MAX_NEVER, 2000).
-define(MAX_RULES, 600).          %% 64 个自定义类型 × (8 条正则 + 1 条提示词规则) 以内

%%====================================================================
%% 读写
%%====================================================================

%% @doc 当前生效的配置：{saved | legacy, 规范化的配置}
-spec get() -> {saved | legacy, map()}.
get() ->
    case lg_config:get(redact_config) of
        B when is_binary(B), B =/= <<>> ->
            case decode(B) of
                {ok, C} -> {saved, C};
                {error, Why} ->
                    logger:warning("redact_config is invalid (~ts); falling back to the legacy settings", [Why]),
                    {legacy, legacy()}
            end;
        _ ->
            {legacy, legacy()}
    end.

%% @doc 校验并保存（写运行参数 redact_config）⇒ {ok, 规范化的配置} | {error, 说明}
-spec save(map()) -> {ok, map()} | {error, binary()}.
save(Input) ->
    case validate(Input) of
        {ok, C} -> ok = lg_config:set(redact_config, iolist_to_binary(json:encode(C))), {ok, C};
        {error, _} = E -> E
    end.

decode(B) ->
    try json:decode(B) of
        M when is_map(M) -> validate(M);
        _ -> {error, <<"not a JSON object">>}
    catch _:_ -> {error, <<"invalid JSON">>}
    end.

%% @doc 从旧运行参数推导（redact_pii 列出的三类开、没列出的这三类关，其余个人信息按目录缺省；
%% redact_rules 每条变成一个正则型自定义类型 CUSTOM_N；redact_ner* 进 model）
-spec legacy() -> map().
legacy() ->
    Pii = [string:trim(X) || X <- binary:split(lg_config:get(redact_pii), <<",">>, [global])],
    Old = [{<<"id_card">>, <<"ID_NUMBER">>}, {<<"bank_card">>, <<"BANK_CARD">>}, {<<"phone">>, <<"PHONE">>}],
    Types = maps:from_list([{K, #{<<"enabled">> => lists:member(N, Pii), <<"action">> => <<"mask">>}} || {N, K} <- Old]),
    Custom = try json:decode(lg_config:get(redact_rules)) of
                 L when is_list(L) ->
                     [#{<<"code">> => <<"CUSTOM_", (integer_to_binary(I))/binary>>,
                        <<"name">> => maps:get(<<"name">>, R, <<"CUSTOM_", (integer_to_binary(I))/binary>>),
                        <<"enabled">> => true, <<"action">> => <<"mask">>,
                        <<"regex">> => [#{<<"pattern">> => P, <<"group">> => 0}],
                        <<"cues">> => null, <<"words">> => [], <<"samples">> => []}
                      || {I, #{<<"pattern">> := P} = R} <- lists:enumerate(L), is_binary(P),
                         element(1, re:compile(P, [unicode])) =:= ok];
                 _ -> []
             catch _:_ -> []
             end,
    (default())#{<<"types">> => Types,
                 <<"model">> => #{<<"enabled">> => lg_config:get(redact_ner) =:= true,
                                  <<"timeout_ms">> => lg_config:get(redact_ner_timeout_ms),
                                  <<"on_fail">> => lg_config:get(redact_ner_on_fail)},
                 <<"custom_types">> => lists:sublist(Custom, ?MAX_CUSTOM)}.

default() ->
    #{<<"scope">> => <<"opt_in">>, <<"record">> => true,
      <<"groups">> => maps:from_keys(?GROUPS, true), <<"types">> => #{},
      <<"model">> => #{<<"enabled">> => true, <<"timeout_ms">> => 3000, <<"on_fail">> => <<"rules">>},
      <<"words">> => [], <<"never">> => [], <<"custom_types">> => []}.

-spec max_custom_types() -> pos_integer().
max_custom_types() -> ?MAX_CUSTOM.

%%====================================================================
%% 类型目录
%%====================================================================

%% @doc 内置类型：beamai_privacy 的目录 + 「自定义词」（WORD，脱敏词缺省归它）
-spec catalog() -> [map()].
catalog() ->
    [maps:remove(class, E) || E <- beamai_privacy_rules:catalog()]
        ++ [#{kind => ?WORD, group => custom, default => true, detector => rule,
              name => #{zh => <<"自定义词"/utf8>>, en => <<"Custom words">>},
              desc => #{zh => <<"脱敏词里没指定类型的词"/utf8>>, en => <<"Words in the word list without a type">>},
              example => <<>>}].

builtin_kinds() -> [K || #{kind := K} <- catalog()].

%% @doc 可以选「保留格式」的内置类型；自定义类型都可选（取舍由用户确认，见 D09 §2.1）
-spec shapeable() -> [binary()].
shapeable() -> ?SHAPEABLE.

%% @doc 某份配置下的全部类型（内置 + 自定义），带生效的开关与动作（给界面与接口用）
-spec types(map()) -> [map()].
types(C) ->
    Types = maps:get(<<"types">>, C),
    Groups = maps:get(<<"groups">>, C),
    Builtin = [E#{custom => false,
                  enabled => type_enabled(K, D, Types),
                  effective => maps:get(atom_to_binary(G), Groups) andalso type_enabled(K, D, Types),
                  action => type_action(K, Types),
                  format => type_format(K, Types),
                  shape => lists:member(K, ?SHAPEABLE)}
               || #{kind := K, group := G, default := D} = E <- catalog()],
    Custom = [#{kind => Code, group => custom, default => true, detector => custom, custom => true,
                name => #{zh => Name, en => Name}, desc => #{zh => <<>>, en => <<>>}, example => <<>>,
                enabled => En, effective => maps:get(<<"custom">>, Groups) andalso En, action => Act,
                format => maps:get(<<"format">>, CT, <<"placeholder">>), shape => true}
              || #{<<"code">> := Code, <<"name">> := Name, <<"enabled">> := En, <<"action">> := Act} = CT
                     <- maps:get(<<"custom_types">>, C)],
    Builtin ++ Custom.

type_enabled(K, Default, Types) ->
    case Types of
        #{K := #{<<"enabled">> := B}} -> B;
        _ -> Default
    end.

type_action(K, Types) ->
    case Types of
        #{K := #{<<"action">> := A}} -> A;
        _ -> <<"mask">>
    end.

type_format(K, Types) ->
    case Types of
        #{K := #{<<"format">> := F}} -> F;
        _ -> <<"placeholder">>
    end.

%% @doc 自定义类型的代码是否合法：大写字母开头，大写字母 / 数字 / 下划线，2–16 字，不与内置类型重名
-spec custom_kind(term()) -> boolean().
custom_kind(Code) when is_binary(Code) ->
    re:run(Code, <<"^[A-Z][A-Z0-9_]{1,15}$">>) =/= nomatch andalso not lists:member(Code, builtin_kinds());
custom_kind(_) -> false.

%%====================================================================
%% 校验与规范化
%%====================================================================

%% @doc 输入（JSON 对象，缺的项取缺省）⇒ {ok, 规范化的配置} | {error, 说明}
-spec validate(term()) -> {ok, map()} | {error, binary()}.
validate(In) when is_map(In) ->
    D = default(),
    try
        Customs = custom_types(maps:get(<<"custom_types">>, In, [])),
        Codes = [C || #{<<"code">> := C} <- Customs],
        Known = builtin_kinds() ++ Codes,
        C = #{<<"scope">> => one_of(<<"scope">>, maps:get(<<"scope">>, In, maps:get(<<"scope">>, D)), ?SCOPES),
              <<"record">> => bool(<<"record">>, maps:get(<<"record">>, In, true)),
              <<"groups">> => groups(maps:get(<<"groups">>, In, #{})),
              <<"types">> => types_in(maps:get(<<"types">>, In, #{}), Known),
              <<"model">> => model(maps:get(<<"model">>, In, maps:get(<<"model">>, D))),
              <<"words">> => words(maps:get(<<"words">>, In, []), Known),
              <<"never">> => never(maps:get(<<"never">>, In, [])),
              <<"custom_types">> => Customs},
        %% 整体编一次：规则总数、正则都要过得去
        case user_compile(C) of
            {ok, _} -> {ok, C};
            {error, Why} -> {error, unicode:characters_to_binary(io_lib:format("rules do not compile: ~0tp", [Why]))}
        end
    catch
        throw:{invalid, Msg} -> {error, unicode:characters_to_binary(Msg)}
    end;
validate(_) ->
    {error, <<"redaction config must be a JSON object">>}.

-spec bad(io:format(), [term()]) -> no_return().
bad(Fmt, Args) -> throw({invalid, io_lib:format(Fmt, Args)}).

one_of(Field, V, Allowed) ->
    lists:member(V, Allowed) orelse bad("~ts must be one of ~ts", [Field, lists:join(", ", Allowed)]),
    V.

bool(_Field, B) when is_boolean(B) -> B;
bool(Field, _) -> bad("~ts must be true or false", [Field]).

int(_Field, N, Min, Max) when is_integer(N), N >= Min, N =< Max -> N;
int(Field, _, Min, Max) -> bad("~ts must be an integer between ~b and ~b", [Field, Min, Max]).

str(Field, B, Max) when is_binary(B) ->
    T = string:trim(B),
    (T =/= <<>> andalso string:length(T) =< Max) orelse bad("~ts must be a non-empty string of at most ~b characters", [Field, Max]),
    T;
str(Field, _, _) -> bad("~ts must be a string", [Field]).

list(Field, L, Max) when is_list(L) ->
    length(L) =< Max orelse bad("~ts: at most ~b entries", [Field, Max]),
    L;
list(Field, _, _) -> bad("~ts must be an array", [Field]).

groups(G) when is_map(G) ->
    maps:from_list([{K, bool(<<"groups.", K/binary>>, maps:get(K, G, true))} || K <- ?GROUPS]);
groups(_) -> bad("groups must be an object", []).

types_in(T, Known) when is_map(T) ->
    maps:map(fun(K, V) ->
                 lists:member(K, Known) orelse bad("unknown type ~ts", [K]),
                 is_map(V) orelse bad("types.~ts must be an object", [K]),
                 #{<<"enabled">> => bool(<<"types.", K/binary, ".enabled">>, maps:get(<<"enabled">>, V, true)),
                   <<"action">> => one_of(<<"types.", K/binary, ".action">>, maps:get(<<"action">>, V, <<"mask">>), ?ACTIONS),
                   <<"format">> => format(<<"types.", K/binary, ".format">>, maps:get(<<"format">>, V, <<"placeholder">>),
                                          lists:member(K, ?SHAPEABLE))}
             end, T);
types_in(_, _) -> bad("types must be an object", []).

%% shape 只开放给密钥 / 有校验位的号码类；旧设置没有 format，按 placeholder 读
format(_Field, <<"placeholder">>, _) -> <<"placeholder">>;
format(_Field, <<"shape">>, true) -> <<"shape">>;
format(Field, <<"shape">>, false) -> bad("~ts: shape is not allowed for this type", [Field]);
format(Field, _, _) -> bad("~ts must be placeholder or shape", [Field]).

model(M) when is_map(M) ->
    #{<<"enabled">> => bool(<<"model.enabled">>, maps:get(<<"enabled">>, M, true)),
      <<"timeout_ms">> => int(<<"model.timeout_ms">>, maps:get(<<"timeout_ms">>, M, 3000), 100, 60000),
      <<"on_fail">> => one_of(<<"model.on_fail">>, maps:get(<<"on_fail">>, M, <<"rules">>), [<<"rules">>, <<"block">>])};
model(_) -> bad("model must be an object", []).

words(L, Known) ->
    [begin
         is_map(W) orelse bad("words[] must be objects", []),
         Type = maps:get(<<"type">>, W, ?WORD),
         lists:member(Type, Known) orelse bad("words: unknown type ~ts", [Type]),
         #{<<"text">> => str(<<"words[].text">>, maps:get(<<"text">>, W, undefined), 200),
           <<"type">> => Type,
           <<"ignore_case">> => bool(<<"words[].ignore_case">>, maps:get(<<"ignore_case">>, W, false)),
           <<"whole_word">> => bool(<<"words[].whole_word">>, maps:get(<<"whole_word">>, W, false))}
     end || W <- list(<<"words">>, L, ?MAX_WORDS)].

never(L) ->
    [str(<<"never[]">>, N, 200) || N <- list(<<"never">>, L, ?MAX_NEVER)].

custom_types(L) ->
    Cs = [custom_type(C) || C <- list(<<"custom_types">>, L, ?MAX_CUSTOM)],
    Codes = [Code || #{<<"code">> := Code} <- Cs],
    length(Codes) =:= length(lists:usort(Codes)) orelse bad("custom type codes must be unique", []),
    Cs.

custom_type(C) when is_map(C) ->
    Code = maps:get(<<"code">>, C, undefined),
    custom_kind(Code) orelse
        bad("custom type code ~0p must be 2–16 of A–Z, 0–9, _ starting with a letter, and not a built-in type", [Code]),
    %% 正则 + 取第几组 + 可选校验：none | luhn（数字部分过 Luhn）| length（值的字数在 min–max 内）
    Regex = [begin
                 Check = one_of(<<Code/binary, ".regex[].check">>, maps:get(<<"check">>, R, <<"none">>), [<<"none">>, <<"luhn">>, <<"length">>]),
                 RMin = int(<<Code/binary, ".regex[].min">>, maps:get(<<"min">>, R, 1), 1, 500),
                 RMax = int(<<Code/binary, ".regex[].max">>, maps:get(<<"max">>, R, 500), RMin, 500),
                 #{<<"pattern">> => P, <<"group">> => int(<<Code/binary, ".regex[].group">>, maps:get(<<"group">>, R, 0), 0, 99),
                   <<"check">> => Check, <<"min">> => RMin, <<"max">> => RMax}
             end || R <- list(<<Code/binary, ".regex">>, maps:get(<<"regex">>, C, []), ?MAX_REGEX), is_map(R),
                    P <- [regex_pattern(Code, R)]],
    Cues = case maps:get(<<"cues">>, C, null) of
               null -> null;
               Q when is_map(Q) ->
                   Ws = [str(<<Code/binary, ".cues.words[]">>, W, 40) || W <- list(<<Code/binary, ".cues.words">>, maps:get(<<"words">>, Q, []), 20)],
                   Ws =/= [] orelse bad("~ts: cue words required", [Code]),
                   Value = one_of(<<Code/binary, ".cues.value">>, maps:get(<<"value">>, Q, <<"word">>), ?VALUES),
                   Min = int(<<Code/binary, ".cues.min">>, maps:get(<<"min">>, Q, 2), 1, 200),
                   Max = int(<<Code/binary, ".cues.max">>, maps:get(<<"max">>, Q, 64), Min, 200),
                   Pat = case Value of
                             <<"regex">> -> regex_pattern(Code, Q);
                             _ -> null
                         end,
                   #{<<"words">> => Ws, <<"value">> => Value, <<"min">> => Min, <<"max">> => Max, <<"pattern">> => Pat};
               _ -> bad("~ts.cues must be an object or null", [Code])
           end,
    Words = [#{<<"text">> => str(<<Code/binary, ".words[].text">>, maps:get(<<"text">>, W, undefined), 200),
               <<"ignore_case">> => bool(<<"ignore_case">>, maps:get(<<"ignore_case">>, W, false)),
               <<"whole_word">> => bool(<<"whole_word">>, maps:get(<<"whole_word">>, W, false))}
             || W <- list(<<Code/binary, ".words">>, maps:get(<<"words">>, C, []), ?MAX_WORDS), is_map(W)],
    (Regex =/= [] orelse Cues =/= null orelse Words =/= []) orelse bad("~ts: needs at least one of regex, cues, words", [Code]),
    T = #{<<"code">> => Code,
          <<"name">> => str(<<Code/binary, ".name">>, maps:get(<<"name">>, C, Code), 32),
          <<"enabled">> => bool(<<Code/binary, ".enabled">>, maps:get(<<"enabled">>, C, true)),
          <<"action">> => one_of(<<Code/binary, ".action">>, maps:get(<<"action">>, C, <<"mask">>), ?ACTIONS),
          <<"format">> => format(<<Code/binary, ".format">>, maps:get(<<"format">>, C, <<"placeholder">>), true),
          <<"regex">> => Regex, <<"cues">> => Cues, <<"words">> => Words,
          <<"samples">> => [str(<<Code/binary, ".samples[]">>, S, 500) || S <- list(<<Code/binary, ".samples">>, maps:get(<<"samples">>, C, []), 10)]},
    check_samples(T),
    T;
custom_type(_) -> bad("custom_types[] must be objects", []).

%% 正则要能编译、不能匹配空串（否则处处命中）
regex_pattern(Code, R) ->
    P = case maps:get(<<"pattern">>, R, undefined) of
            B when is_binary(B), B =/= <<>>, byte_size(B) =< 500 -> B;
            _ -> bad("~ts: regex pattern must be a non-empty string of at most 500 bytes", [Code])
        end,
    case re:compile(P, [unicode]) of
        {ok, MP} ->
            re:run(<<>>, MP) =:= nomatch orelse bad("~ts: regex ~ts matches the empty string", [Code, P]),
            P;
        {error, {Why, At}} -> bad("~ts: regex ~ts is invalid: ~ts at ~b", [Code, P, Why, At])
    end.

%% 样例：只编这一个类型，每条样例都要被认成它
check_samples(#{<<"samples">> := []}) -> ok;
check_samples(#{<<"code">> := Code, <<"samples">> := Samples} = T) ->
    case beamai_privacy_words:compile(user_cfg([T#{<<"enabled">> => true}], []), #{max_rules => ?MAX_RULES}) of
        {ok, U} ->
            E = #{user => U, checks => checks([T])},
            [bad("~ts: sample ~0tp is not matched", [Code, S])
             || S <- Samples, not lists:any(fun(#{kind := K}) -> K =:= Code end, find_user(E, S))],
            ok;
        {error, Why} -> bad("~ts: rules do not compile: ~0p", [Code, Why])
    end.

%%====================================================================
%% 识别引擎
%%====================================================================

%% @doc 当前配置的引擎（按配置与相关运行参数缓存）
-spec engine() -> map().
engine() ->
    {Src, C} = ?MODULE:get(),
    Key = {Src, C},
    case persistent_term:get({?MODULE, engine}, undefined) of
        {Key, E} -> E;
        _ ->
            E = (engine(C))#{source => Src},
            persistent_term:put({?MODULE, engine}, {Key, E}),
            E
    end.

%% @doc 某份（已规范化的）配置 ⇒ 引擎：
%%   scope、record；enabled（内置类型 ⇒ 是否生效）、actions（全部类型 ⇒ mask | warn | block）；
%%   user（编好的脱敏词 / 自定义类型 / 从不脱敏）；zhname（人名启发式）；ner_kinds（交给小模型的类型）；model
-spec engine(map()) -> map().
engine(C) ->
    Ts = types(C),
    On = maps:from_list([{K, Eff} || #{kind := K, effective := Eff} <- Ts]),
    Actions = maps:from_list([{K, binary_to_atom(A)} || #{kind := K, action := A} <- Ts]),
    Formats = maps:from_list([{K, binary_to_atom(F)} || #{kind := K, format := F} <- Ts]),
    Enabled = maps:from_list([{K, maps:get(K, On)} || K <- [K || #{kind := K} <- beamai_privacy_rules:catalog()]]),
    Customs = [CT || #{<<"code">> := Code} = CT <- maps:get(<<"custom_types">>, C), maps:get(Code, On)],
    Words = [W || #{<<"type">> := T} = W <- maps:get(<<"words">>, C), maps:get(T, On, false)],
    User = case beamai_privacy_words:compile(user_cfg(Customs, Words, maps:get(<<"never">>, C)), #{max_rules => ?MAX_RULES}) of
               {ok, U} -> U;
               {error, Why} -> logger:warning("redaction rules do not compile: ~0p", [Why]), undefined
           end,
    Model = maps:get(<<"model">>, C),
    #{scope => binary_to_atom(maps:get(<<"scope">>, C)),
      record => maps:get(<<"record">>, C),
      enabled => Enabled,
      actions => Actions,
      formats => Formats,
      user => User,
      checks => checks(Customs),
      custom_kinds => [Code || #{<<"code">> := Code} <- maps:get(<<"custom_types">>, C)] ++ [?WORD],
      groups => maps:from_list([{K, atom_to_binary(G)} || #{kind := K, group := G} <- Ts]),
      zhname => maps:get(<<"PERSON">>, On),
      ner_kinds => [K || K <- [<<"PERSON">>, <<"ADDRESS">>], maps:get(K, On)],
      model => #{enabled => maps:get(<<"enabled">>, Model), timeout_ms => maps:get(<<"timeout_ms">>, Model),
                 on_fail => binary_to_atom(maps:get(<<"on_fail">>, Model))}}.

user_compile(C) ->
    beamai_privacy_words:compile(user_cfg(maps:get(<<"custom_types">>, C), maps:get(<<"words">>, C),
                                          maps:get(<<"never">>, C)), #{max_rules => ?MAX_RULES}).

user_cfg(Customs, Words) -> user_cfg(Customs, Words, []).

%% 自定义类型 + 脱敏词 ⇒ beamai_privacy_words 的配置
user_cfg(Customs, Words, Never) ->
    #{words => [#{text => T, kind => Ty, ignore_case => IC, whole_word => WW}
                || #{<<"text">> := T, <<"type">> := Ty, <<"ignore_case">> := IC, <<"whole_word">> := WW} <- Words]
               ++ [#{text => T, kind => Code, ignore_case => IC, whole_word => WW}
                   || #{<<"code">> := Code, <<"words">> := Ws} <- Customs,
                      #{<<"text">> := T, <<"ignore_case">> := IC, <<"whole_word">> := WW} <- Ws],
      rules => lists:append([custom_rules(CT) || CT <- Customs]),
      never => Never}.

custom_rules(#{<<"code">> := Code, <<"regex">> := Rs, <<"cues">> := Cues}) ->
    [#{regex => P, group => G, kind => rule_kind(Code, I, R)}
     || {I, #{<<"pattern">> := P, <<"group">> := G} = R} <- lists:enumerate(Rs)]
        ++ case Cues of
               null -> [];
               #{<<"words">> := Ws, <<"value">> := V, <<"min">> := Min, <<"max">> := Max, <<"pattern">> := P} ->
                   Value = case V of
                               <<"regex">> -> {regex, P};
                               _ -> binary_to_atom(V)
                           end,
                   [#{cues => Ws, value => Value, min => Min, max => Max, kind => Code}]
           end.

%% 带校验的正则规则用内部类型 <代码>~<序号> 编进去，命中后由 find_user/2 校验、改回 <代码>
rule_kind(Code, _I, #{<<"check">> := <<"none">>}) -> Code;
rule_kind(Code, I, _R) -> <<Code/binary, "~", (integer_to_binary(I))/binary>>.

checks(Customs) ->
    maps:from_list([{rule_kind(Code, I, R), {Code, binary_to_atom(Ck), Min, Max}}
                    || #{<<"code">> := Code, <<"regex">> := Rs} <- Customs,
                       {I, #{<<"check">> := Ck, <<"min">> := Min, <<"max">> := Max} = R} <- lists:enumerate(Rs),
                       Ck =/= <<"none">>]).

%% @doc 脱敏词 / 自定义类型在一段文字里的命中（beamai_privacy_words 的 span，finder = user）；
%% 带校验的正则命中过一遍校验，类型改回自定义类型的代码
-spec find_user(map(), binary()) -> [map()].
find_user(#{user := undefined}, _Text) -> [];
find_user(#{user := U} = E, Text) ->
    Checks = maps:get(checks, E, #{}),
    lists:filtermap(fun(#{kind := K, start := S, 'end' := End} = Sp) ->
                            case Checks of
                                #{K := {Code, Check, Min, Max}} ->
                                    case check(Check, binary:part(Text, S, End - S), Min, Max) of
                                        true -> {true, Sp#{kind => Code}};
                                        false -> false
                                    end;
                                _ -> true
                            end
                    end, beamai_privacy_words:find(U, Text)).

check(luhn, V, _Min, _Max) ->
    Ds = << <<C>> || <<C>> <= V, C >= $0, C =< $9 >>,
    byte_size(Ds) >= 2 andalso beamai_privacy_checks:luhn(Ds);
check(length, V, Min, Max) ->
    N = string:length(V),
    N >= Min andalso N =< Max.
