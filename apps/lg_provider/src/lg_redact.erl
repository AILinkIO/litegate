%% @doc 敏感信息脱敏：发往上游前把敏感内容换成占位符，回复中出现占位符时换回原值，客户端无感知。
%%
%% 要遮什么由脱敏设置决定（lg_redact_cfg，designs/D08-redaction-center.md）：识别内核是 beamai_privacy
%% （22 类内置类型、脱敏词、自定义类型的正则 / 提示词 / 词表、从不脱敏），外加 LiteGate 自己的 lgk- 与 gho_ / ghs_ 等
%% GitHub 令牌（API_KEY 的附加规则）、中文人名启发式，以及本地小模型认出的人名 / 地址（lg_slm_ner 给的实体，
%% 作为字面规则在整个请求体里都遮：历史、工具结果、系统提示里出现的同一个名字一并换掉）。
%% 合并：起点最早 → 最长 → 来源（用户的 > 内置规则 > 人名启发式 > 模型）；已有的占位符里面不再找；从不脱敏名单里的值放过
%% （用户自己定义的命中、API Key 形状的值除外）。
%% 动作：mask 换成占位符；warn 原样发出、只计数；block 计数并由调用方拦下请求（400）。
%% 占位符带类型：[[LG_<类型>_<N>]]（[[LG_EMAIL_3]]、[[LG_EMPLOYEE_ID_5]]）；同一请求内同一个值用同一个占位符，编号在各类型间共用。
%% 不改动：上游签名过的内容（Anthropic thinking / redacted_thinking 块、Responses 的 encrypted_content）与 data: 开头的内联文件。
%% 思考块的文字也不还原：思考块带签名，客户端下一轮原样发回时必须与上游生成的一致，所以客户端看到的思考里保留占位符。
%% 工具调用参数（arguments、partial_json）本身是 JSON 文本，还原时按 JSON 字符串转义原值。
-module(lg_redact).

-export([scan/2, scan/3, scan/4, detect/3, preview/3, restore/2, restore/3, restore_json/2, validate/2,
         user_texts/2, placeholder_start/0, placeholder_kind/1, summary/2, placeholder_map/1]).
-export([stream_new/2, stream_frames/2, stream_finish/1]).

-define(PH_START, <<"[[LG_">>).       %% 所有占位符的公共开头：[[LG_<KIND>_<N>]]
-define(SKIP_KEYS, [<<"signature">>, <<"encrypted_content">>, <<"data">>]).
%% beamai_privacy 没有、LiteGate 要认的 API Key：自己的 lgk-，GitHub 的 gho_ / ghu_ / ghs_ / ghr_ 令牌
-define(EXTRA_KEYS_RE, "(?<![A-Za-z0-9_\\-])(?:lgk-[A-Za-z0-9_\\-]{16,}|gh[pousr]_[A-Za-z0-9]{30,})(?![A-Za-z0-9_\\-])").
-define(PH_RE, "\\[\\[LG_[A-Z][A-Z0-9_]*_\\d+\\]\\]").

-type mapping() :: #{binary() => binary()}.   %% 占位符 → 原值
-type stats() :: #{types := #{binary() => pos_integer()}, sources := #{atom() => pos_integer()},
                   warned := #{binary() => pos_integer()}, blocked := #{binary() => pos_integer()},
                   shaped := #{binary() => pos_integer()}, fallback := non_neg_integer()}.
-export_type([mapping/0, stats/0]).

%%====================================================================
%% 运行参数校验
%%====================================================================

-define(PII, [<<"id_card">>, <<"bank_card">>, <<"phone">>]).

%% @doc 运行参数的校验：redact_config（脱敏设置），以及旧参数 redact_rules / redact_pii / redact_ner_on_fail（其余 key 一律 ok）。
-spec validate(atom(), term()) -> ok | {error, binary()}.
validate(redact_rules, <<>>) -> ok;
validate(redact_rules, B) when is_binary(B) ->
    try json:decode(B) of
        L when is_list(L) ->
            Bad = [X || X <- L, not valid_rule(X)],
            case Bad of
                [] -> ok;
                _ -> {error, <<"Each rule must be {\"name\": string, \"pattern\": valid regex}">>}
            end;
        _ -> {error, <<"redact_rules must be a JSON array">>}
    catch _:_ -> {error, <<"redact_rules must be a JSON array">>}
    end;
validate(redact_pii, B) when is_binary(B) ->
    case [X || X <- pii_list(B), not lists:member(X, ?PII)] of
        [] -> ok;
        [X | _] -> {error, <<"Unknown PII category: ", X/binary, " (id_card, bank_card, phone)">>}
    end;
validate(redact_ner_on_fail, V) when V =:= <<"rules">>; V =:= <<"block">> -> ok;
validate(redact_ner_on_fail, _) -> {error, <<"redact_ner_on_fail must be rules or block">>};
validate(redact_config, <<>>) -> ok;
validate(redact_config, B) when is_binary(B) ->
    try json:decode(B) of
        M when is_map(M) ->
            case lg_redact_cfg:validate(M) of
                {ok, _} -> ok;
                {error, _} = E -> E
            end;
        _ -> {error, <<"redact_config must be a JSON object">>}
    catch _:_ -> {error, <<"redact_config must be a JSON object">>}
    end;
validate(_, _) -> ok.

valid_rule(#{<<"name">> := N, <<"pattern">> := P}) when is_binary(N), N =/= <<>>, is_binary(P), P =/= <<>> ->
    element(1, re:compile(P, [unicode])) =:= ok;
valid_rule(_) -> false.

pii_list(B) -> [string:trim(X) || X <- binary:split(B, <<",">>, [global]), string:trim(X) =/= <<>>].

%%====================================================================
%% 脱敏
%%====================================================================

%% @doc 请求体里用户自己写的文字（模型识别只读这些；系统提示、工具结果、助手回合不送）：
%% OpenAI / Anthropic 的 role = user 消息的字符串内容与 text 部件（Anthropic 的 tool_result 块不算）；
%% Responses 的字符串 input，或 role = user 的输入项里的 input_text / text 部件。
-spec user_texts(openai | anthropic | responses | atom(), term()) -> [binary()].
user_texts(responses, #{<<"input">> := In}) when is_binary(In) ->
    [In];
user_texts(responses, #{<<"input">> := Items}) when is_list(Items) ->
    [T || #{<<"role">> := <<"user">>} = It <- Items, T <- content_texts(maps:get(<<"content">>, It, <<>>))];
user_texts(_, #{<<"messages">> := Ms}) when is_list(Ms) ->
    [T || #{<<"role">> := <<"user">>} = M <- Ms, T <- content_texts(maps:get(<<"content">>, M, <<>>))];
user_texts(_, _) ->
    [].

content_texts(B) when is_binary(B) -> [B];
content_texts(L) when is_list(L) ->
    [T || #{<<"type">> := Ty, <<"text">> := T} <- L, is_binary(T),
          Ty =:= <<"text">> orelse Ty =:= <<"input_text">>];
content_texts(_) -> [].

%% @doc 占位符里的类型：[[LG_EMPLOYEE_ID_3]] ⇒ EMPLOYEE_ID
-spec placeholder_kind(binary()) -> binary().
placeholder_kind(Ph) ->
    Inner = binary:part(Ph, byte_size(?PH_START), byte_size(Ph) - byte_size(?PH_START) - 2),
    [_N | Rev] = lists:reverse(binary:split(Inner, <<"_">>, [global])),
    iolist_to_binary(lists:join(<<"_">>, lists:reverse(Rev))).

%% @doc 请求日志的 redaction 字段（不含原值）：types / warned（#{类型 => 几处}）、sources（#{来源 => 几处}）、
%% groups（#{分组 => 几处}，遮掉的与只提醒的都算，按请求列表筛选用）。没有命中 ⇒ undefined
-spec summary(stats(), map()) -> map() | undefined.
summary(#{types := T, warned := W, sources := S, shaped := Shaped, fallback := Fallback}, Engine)
    when map_size(T) + map_size(W) + map_size(Shaped) + Fallback > 0 ->
    G = maps:get(groups, Engine, #{}),
    Groups = maps:fold(fun(K, N, Acc) ->
                               Gr = binary_to_atom(maps:get(K, G, <<"custom">>)),
                               maps:update_with(Gr, fun(X) -> X + N end, N, Acc)
                       end, #{}, maps:merge_with(fun(_, A, B) -> A + B end, T, W)),
    #{types => T, warned => W, sources => S, groups => Groups, shaped => Shaped, fallback => Fallback};
summary(_, _) ->
    undefined.

%% @doc 占位符的公共开头（还原前的快速判断用）
-spec placeholder_start() -> binary().
placeholder_start() -> ?PH_START.

%% @doc 脱敏请求体（JSON map）：{新请求体, 占位符 → 原值, 统计}。Engine 来自 lg_redact_cfg:engine/0,1。
-spec scan(term(), map()) -> {term(), mapping(), stats()}.
scan(Body, Engine) ->
    scan(Body, Engine, []).

%% @doc 同 scan/2；Entities 是小模型认出的 [{类型, 原文}]（只认引擎里 ner_kinds 开着的类型）
-spec scan(term(), map(), [{binary(), binary()}]) -> {term(), mapping(), stats()}.
scan(Body, Engine, Entities) ->
    scan(Body, Engine, Entities, undefined).

%% @doc 同 scan/3；KeyID 用来派生「保留格式」替身的钥匙（试一试用固定 preview，网关用 API Key ID）。
-spec scan(term(), map(), [{binary(), binary()}], binary() | undefined) -> {term(), mapping(), stats()}.
scan(Body, Engine, Entities, KeyID) ->
    E0 = Engine#{entities => entity_patterns(Entities, maps:get(ner_kinds, Engine, [])),
                 shape_key => KeyID},
    E = case uses_shape(E0) of
            true -> E0#{body => iolist_to_binary(json:encode(Body))};
            false -> E0
        end,
    {B, {_, Map, Stats}} = walk(Body, E, {#{}, #{}, empty_stats()}),
    {B, Map, Stats}.

empty_stats() -> #{types => #{}, sources => #{}, warned => #{}, blocked => #{},
                   shaped => #{}, fallback => 0}.

%% 本次有没有生效的 mask + shape 类型；没有就不用序列化原请求体
uses_shape(E) ->
    #{enabled := Enabled, actions := Actions, formats := Formats} = E,
    lists:any(fun(K) -> maps:get(K, Enabled, false) andalso maps:get(K, Actions, mask) =:= mask
                          andalso maps:get(K, Formats, placeholder) =:= shape end,
              maps:keys(Enabled)).

%% 小模型认出的实体 ⇒ 每种类型一个多模式匹配；少于 2 个字的丢掉（太容易误伤别的词）
entity_patterns(Entities, Kinds) ->
    ByKind = lists:foldl(fun({K, T}, Acc) when is_binary(K), is_binary(T) ->
                                 case lists:member(K, Kinds) andalso string:length(T) >= 2 of
                                     true -> maps:update_with(K, fun(L) -> [T | L] end, [T], Acc);
                                     false -> Acc
                                 end;
                            (_, Acc) -> Acc
                         end, #{}, Entities),
    [{K, binary:compile_pattern(lists:usort(Ts))} || {K, Ts} <- lists:sort(maps:to_list(ByKind))].

walk(M, E, Acc) when is_map(M) ->
    case M of
        #{<<"type">> := T} when T =:= <<"thinking">>; T =:= <<"redacted_thinking">> -> {M, Acc};
        _ ->
            maps:fold(fun(K, V, {Out, A}) ->
                              case lists:member(K, ?SKIP_KEYS) of
                                  true -> {Out#{K => V}, A};
                                  false -> {V1, A1} = walk(V, E, A), {Out#{K => V1}, A1}
                              end
                      end, {#{}, Acc}, M)
    end;
walk(L, E, Acc) when is_list(L) ->
    lists:mapfoldl(fun(X, A) -> walk(X, E, A) end, Acc, L);
walk(<<"data:", _/binary>> = B, _E, Acc) ->
    {B, Acc};
walk(B, E, Acc) when is_binary(B) ->
    apply_spans(B, detect(B, E, maps:get(entities, E, [])), E, Acc);
walk(V, _E, Acc) ->
    {V, Acc}.

%% @doc 一段文字里要处理的命中（已合并去重叠）：[#{start, end, kind, finder}]（字节偏移）
-spec detect(binary(), map(), [{binary(), binary:cp()}]) -> [map()].
detect(<<>>, _E, _Ents) -> [];
detect(Text, E, Ents) ->
    #{enabled := Enabled, user := User} = E,
    Extra = case maps:get(<<"API_KEY">>, Enabled, false) of
                true ->
                    MP = persistent_term_rx(extra_keys, ?EXTRA_KEYS_RE),
                    [#{start => S, 'end' => S + L, kind => <<"API_KEY">>, finder => builtin}
                     || [{S, L}] <- run_all(Text, MP)];
                false -> []
            end,
    Zh = case maps:get(zhname, E, false) of
             true -> beamai_privacy_zhname:find(Text);
             false -> []
         end,
    Model = [#{start => S, 'end' => S + L, kind => K, finder => model}
             || {K, CP} <- Ents, {S, L} <- binary:matches(Text, CP)],
    Spans = beamai_privacy_rules:find_all(Text, Enabled) ++ Extra
        ++ lg_redact_cfg:find_user(E, Text) ++ Zh ++ Model,
    Taken = [{S, S + L} || [{S, L}] <- run_all(Text, persistent_term_rx(placeholder, ?PH_RE))],
    resolve([Sp || Sp <- Spans, keep(Text, Sp, User, Taken)]).

keep(Text, #{start := S, 'end' := E} = Sp, User, Taken) when S >= 0, S < E ->
    V = binary:part(Text, S, E - S),
    string:trim(V) =/= <<>>
        andalso not lists:any(fun({A, B}) -> S < B andalso E > A end, Taken)
        andalso (maps:get(finder, Sp) =:= user orelse not beamai_privacy_words:never(User, V));
keep(_Text, _Sp, _User, _Taken) ->
    false.

%% 起点最早 → 最长 → 来源优先级，贪心取不重叠的
resolve(Spans) ->
    Prio = fun(user) -> 0; (builtin) -> 1; (zhname) -> 2; (model) -> 3; (_) -> 9 end,
    Sorted = lists:sort(fun(#{start := S1, 'end' := E1, finder := F1}, #{start := S2, 'end' := E2, finder := F2}) ->
                                {S1, -E1, Prio(F1)} =< {S2, -E2, Prio(F2)}
                        end, Spans),
    {Acc, _} = lists:foldl(fun(#{start := S, 'end' := E} = Sp, {A, End}) when S >= End -> {[Sp | A], E};
                              (_, AE) -> AE
                           end, {[], 0}, Sorted),
    lists:reverse(Acc).

apply_spans(Text, [], _E, Acc) ->
    {Text, Acc};
apply_spans(Text, Spans, E, Acc0) ->
    {Parts, Acc, Last} =
        lists:foldl(fun(#{start := S, 'end' := End, kind := K} = Sp, {Ps, A, From}) ->
                            V = binary:part(Text, S, End - S),
                            {Out, A1} = act(K, V, Sp, E, A),
                            {[Out, binary:part(Text, From, S - From) | Ps], A1, End}
                    end, {[], Acc0, 0}, Spans),
    {iolist_to_binary(lists:reverse([binary:part(Text, Last, byte_size(Text) - Last) | Parts])), Acc}.

%% 按动作处理一处命中：mask / block 换占位符并计数；warn 原样留、只计数
act(K, V, Sp, E, {Fwd, Rev, Stats}) ->
    case maps:get(K, maps:get(actions, E, #{}), mask) of
        warn ->
            {V, {Fwd, Rev, bump(warned, K, Stats)}};
        Action ->
            {Ph, {Fwd1, Rev1}, Stats1} = replacement(K, V, E, {Fwd, Rev}, Stats),
            S1 = bump(types, K, maps:update_with(sources, fun(M) -> bump_key(source(Sp, K, E), M) end, Stats1)),
            %% block 也换占位符（不发上游）；shape 只对 mask 有意义
            Stats2 = case Action of block -> bump(blocked, K, S1); _ -> S1 end,
            {Ph, {Fwd1, Rev1, Stats2}}
    end.

replacement(K, V, E, A, Stats) ->
    case shape(K, E) andalso maps:get(shape_key, E, undefined) =/= undefined of
        true -> shape(K, V, E, A, Stats);
        false ->
            {Ph, A1} = placeholder(K, V, A),
            {Ph, A1, Stats}
    end.

shape(K, E) ->
    maps:get(K, maps:get(formats, E, #{}), placeholder) =:= shape
        andalso maps:get(K, maps:get(actions, E, #{}), mask) =:= mask.

%% 按请求 Key 派生稳定钥匙生成同格式替身；冲突时退回占位符并计数 fallback
shape(K, V, E, {Fwd, Rev}, Stats) ->
    Key = lg_crypto:mac(<<"litegate/redact-shape/v1">>, maps:get(shape_key, E)),
    Fake = beamai_privacy_shape:fake(Key, K, V),
    Conflicts = binary:match(maps:get(body, E, <<>>), Fake) =/= nomatch
        orelse maps:get(Fake, Rev, Fake) =/= Fake
        orelse maps:is_key(Fake, Fwd)
        orelse binary:match(Fake, ?PH_START) =/= nomatch,
    case Conflicts orelse Fake =:= V of
        true ->
            {Ph, A} = placeholder(K, V, {Fwd, Rev}),
            {Ph, A, maps:update_with(fallback, fun(N) -> N + 1 end, Stats)};
        false ->
            %% 编号与占位符共用一套：同一请求里，值与替身都只占一个序号
            _ = <<?PH_START/binary, K/binary, "_", (integer_to_binary(map_size(Fwd) + 1))/binary, "]]">>,
            {Fake, {Fwd#{V => Fake}, Rev#{Fake => V}}, bump(shaped, K, Stats)}
    end.

source(#{finder := builtin}, _K, _E) -> rule;
source(#{finder := zhname}, _K, _E) -> heuristic;
source(#{finder := model}, _K, _E) -> model;
source(#{finder := user}, _K, _E) -> custom.

bump(Field, K, Stats) -> maps:update_with(Field, fun(M) -> bump_key(K, M) end, Stats).
bump_key(K, M) -> maps:update_with(K, fun(N) -> N + 1 end, 1, M).

placeholder(Kind, V, {Fwd, Rev} = A) ->
    case maps:find(V, Fwd) of
        {ok, Ph} -> {Ph, A};
        error ->
            Ph = <<?PH_START/binary, Kind/binary, "_", (integer_to_binary(map_size(Fwd) + 1))/binary, "]]">>,
            {Ph, {Fwd#{V => Ph}, Rev#{Ph => V}}}
    end.

%% @doc 「试一试」：一段文字 ⇒ 分段（命中的段带类型 / 来源 / 动作 / 占位符）、脱敏后的全文、还原回来的全文。
%% 不进任何统计、不写任何东西
-spec preview(binary(), map(), [{binary(), binary()}]) -> map().
preview(Text, Engine, Entities) ->
    E = Engine#{entities => entity_patterns(Entities, maps:get(ner_kinds, Engine, [])),
                shape_key => <<"preview">>, body => Text},
    Spans = detect(Text, E, maps:get(entities, E)),
    {Segs, {_, Map, Stats}, Last} =
        lists:foldl(fun(#{start := S, 'end' := End, kind := K} = Sp, {Acc, A, From}) ->
                            V = binary:part(Text, S, End - S),
                            {Out, A1} = act(K, V, Sp, E, A),
                            Gap = [#{text => binary:part(Text, From, S - From)} || S > From],
                            Seg = #{text => V, kind => K, source => source(Sp, K, E),
                                    action => maps:get(K, maps:get(actions, E, #{}), mask),
                                    placeholder => case Out of V -> null; _ -> Out end,
                                    format => case shape(K, E) andalso Out =/= V of
                                                  true -> <<"shape">>;
                                                  false -> <<"placeholder">>
                                              end},
                            {[Seg | lists:reverse(Gap) ++ Acc], A1, End}
                    end, {[], {#{}, #{}, empty_stats()}, 0}, Spans),
    Tail = [#{text => binary:part(Text, Last, byte_size(Text) - Last)} || Last < byte_size(Text)],
    Segments = lists:reverse(Segs) ++ Tail,
    Masked = iolist_to_binary([case Sg of #{placeholder := P} when is_binary(P) -> P; #{text := T} -> T end || Sg <- Segments]),
    #{segments => Segments, masked => Masked, restored => restore(Masked, Map), stats => Stats}.

%% @doc 映射里真正的占位符（保留格式的替身没有公共开头；按值记录只按占位符取类型）
-spec placeholder_map(mapping()) -> mapping().
placeholder_map(Map) ->
    maps:filter(fun(K, _) -> byte_size(K) >= byte_size(?PH_START)
                              andalso binary:part(K, 0, byte_size(?PH_START)) =:= ?PH_START end, Map).

run_all(Text, MP) ->
    case re:run(Text, MP, [global, {capture, first, index}]) of
        {match, Ms} -> Ms;
        nomatch -> []
    end.

persistent_term_rx(Key, Pattern) ->
    case persistent_term:get({?MODULE, Key}, undefined) of
        undefined ->
            {ok, MP} = re:compile(Pattern, [unicode]),
            persistent_term:put({?MODULE, Key}, MP),
            MP;
        MP -> MP
    end.

%%====================================================================
%% 还原
%%====================================================================

%% @doc 在一段文字里把占位符换回原值。
-spec restore(binary(), mapping()) -> binary().
restore(Text, Map) ->
    restore(Text, Map, plain).

%% json：文字处在 JSON 字符串里（工具参数），原值按 JSON 转义后再放回
-spec restore(binary(), mapping(), plain | json) -> binary().
restore(Text, Map, _) when map_size(Map) =:= 0 -> Text;
restore(Text, Map, Mode) ->
    lists:foldl(fun({K, V}, T) -> binary:replace(T, K, V, [global]) end, Text, restore_pairs(Map, Mode)).

escape(V, json) ->
    Q = iolist_to_binary(json:encode(V)),
    binary:part(Q, 1, byte_size(Q) - 2).

%% plain 是「键 → 原值」；json 先用「转义后的替身 → 转义后的原值」，再把没转义的替身换回转义后的原值
restore_pairs(Map, plain) ->
    maps:to_list(Map);
restore_pairs(Map, json) ->
    [case escape(K, json) =:= K of
         true -> {K, escape(V, json)};
         false -> {escape(K, json), escape(V, json)}
     end || K := V <- Map]
        ++ [{K, escape(V, json)} || K := V <- Map, escape(K, json) =/= K].

%% @doc 在解码后的 JSON 里把所有字符串中的占位符换回原值（非流式回复、流式中的完整对象）。
-spec restore_json(term(), mapping()) -> term().
restore_json(J, Map) when map_size(Map) =:= 0 -> J;
restore_json(J, Map) -> rj(J, Map, plain).

rj(#{<<"type">> := T} = M, _Map, _) when T =:= <<"thinking">>; T =:= <<"redacted_thinking">> -> M;
rj(M, Map, _) when is_map(M) ->
    maps:map(fun(K, V) when K =:= <<"arguments">>; K =:= <<"partial_json">> -> rj(V, Map, json);
                (K, V) -> case lists:member(K, ?SKIP_KEYS) of
                              true -> V;
                              false -> rj(V, Map, plain)
                          end
             end, M);
rj(L, Map, Mode) when is_list(L) -> [rj(X, Map, Mode) || X <- L];
rj(B, Map, Mode) when is_binary(B) -> restore(B, Map, Mode);
rj(V, _, _) -> V.

%%====================================================================
%% 流式还原
%%====================================================================
%% 占位符可能被切在两个分片之间：每个字段（正文、推理、某个工具调用的参数……）各自暂存「可能是占位符开头」的尾巴，
%% 下一片拼上再还原；字段结束（finish_reason、content_block_stop、*.done）时把暂存的部分补发出去。

-record(rs, {
    format :: openai | anthropic | responses,
    map :: mapping(),
    plain :: boolean(),                  %% 映射里有没有同格式替身（有替身时不能按 "[[" 做快速判断）
    carry = #{} :: #{term() => binary()},
    blocks = #{} :: #{integer() => text | json | skip}   %% Anthropic：内容块类型
}).

-type stream() :: #rs{}.

-spec stream_new(openai | anthropic | responses, mapping()) -> stream().
stream_new(F, Map) ->
    Plain = lists:any(fun(K) -> byte_size(K) < byte_size(?PH_START)
                                      orelse binary:part(K, 0, byte_size(?PH_START)) =/= ?PH_START end,
                      maps:keys(Map)),
    #rs{format = F, map = Map, plain = Plain}.

%% @doc 处理一批写给客户端的 SSE 帧（客户端格式）。
-spec stream_frames(iodata(), stream()) -> {iodata(), stream()}.
stream_frames(Frames, #rs{map = Map} = S) when map_size(Map) =:= 0 ->
    {Frames, S};
stream_frames(Frames, #rs{carry = C} = S) ->
    Bin = iolist_to_binary(Frames),
    case not S#rs.plain andalso binary:match(Bin, <<"[">>) =:= nomatch
        andalso lists:all(fun(V) -> V =:= <<>> end, maps:values(C)) of
        true -> {Bin, S};
        false ->
            {Evs, _} = lg_sse:parse(Bin),
            {Out, S1} = lists:mapfoldl(fun event/2, S, Evs),
            {Out, S1}
    end.

%% @doc 流结束：返回还没补发的尾巴（一般为空）。
-spec stream_finish(stream()) -> iodata().
stream_finish(#rs{format = openai, carry = C} = S) ->
    Choices = lists:usort([I || {I, _} <- maps:keys(C)] ++ [I || {I, _, _} <- maps:keys(C)]),
    [encode(undefined, #{<<"choices">> => [#{<<"index">> => I, <<"delta">> => D}]})
     || I <- Choices, D <- [element(1, oa_flush(I, #{}, S))], map_size(D) > 0];
stream_finish(_) ->
    [].

event(#{data := <<"[DONE]">>, raw := Raw}, #rs{format = openai} = S) ->
    {[stream_finish(S), Raw], S#rs{carry = #{}}};
event(#{event := E, data := D, raw := Raw}, S) ->
    case catch json:decode(D) of
        J when is_map(J) ->
            {Js, S1} = ev(S#rs.format, J, S),
            {[encode(E, X) || X <- Js], S1};
        _ ->
            {Raw, S}
    end.

encode(undefined, J) -> lg_sse:encode(iolist_to_binary(json:encode(J)));
encode(E, J) -> lg_sse:encode(E, iolist_to_binary(json:encode(J))).

%% ---- OpenAI Chat：choices[].delta.content / reasoning_content / tool_calls[].function.arguments
ev(openai, #{<<"choices">> := Cs} = J, S0) when is_list(Cs) ->
    {Cs1, S} = lists:mapfoldl(fun oa_choice/2, S0, Cs),
    {[restore_json(J#{<<"choices">> => Cs1}, S#rs.map)], S};
%% ---- Anthropic
ev(anthropic, #{<<"type">> := <<"content_block_start">>, <<"index">> := I, <<"content_block">> := B} = J, S) ->
    Kind = case B of
               #{<<"type">> := <<"text">>} -> text;
               #{<<"type">> := T} when T =:= <<"tool_use">>; T =:= <<"server_tool_use">> -> json;
               _ -> skip
           end,
    {[restore_json(J, S#rs.map)], S#rs{blocks = (S#rs.blocks)#{I => Kind}}};
ev(anthropic, #{<<"type">> := <<"content_block_delta">>, <<"index">> := I,
                <<"delta">> := #{<<"type">> := <<"text_delta">>, <<"text">> := T} = D} = J, S) ->
    {T1, S1} = text({I}, T, plain, S),
    {[J#{<<"delta">> => D#{<<"text">> => T1}}], S1};
ev(anthropic, #{<<"type">> := <<"content_block_delta">>, <<"index">> := I,
                <<"delta">> := #{<<"type">> := <<"input_json_delta">>, <<"partial_json">> := T} = D} = J, S) ->
    {T1, S1} = text({I}, T, json, S),
    {[J#{<<"delta">> => D#{<<"partial_json">> => T1}}], S1};
ev(anthropic, #{<<"type">> := <<"content_block_delta">>} = J, S) ->
    {[J], S};
ev(anthropic, #{<<"type">> := <<"content_block_stop">>, <<"index">> := I} = J, #rs{carry = C} = S) ->
    case maps:take({I}, C) of
        {Tail, C1} when Tail =/= <<>> ->
            Delta = case maps:get(I, S#rs.blocks, text) of
                        json -> #{<<"type">> => <<"input_json_delta">>, <<"partial_json">> => Tail};
                        _ -> #{<<"type">> => <<"text_delta">>, <<"text">> => Tail}
                    end,
            {[#{<<"type">> => <<"content_block_delta">>, <<"index">> => I, <<"delta">> => Delta}, J], S#rs{carry = C1}};
        _ ->
            {[J], S#rs{carry = maps:remove({I}, C)}}
    end;
%% ---- Responses：*.delta 分片，对应的 *.done 前补发暂存部分
ev(responses, #{<<"type">> := T, <<"delta">> := D} = J, S) when is_binary(D) ->
    case binary:longest_common_suffix([T, <<".delta">>]) of
        6 ->
            {D1, S1} = text(resp_field(T, J), D, resp_mode(T), S),
            {[J#{<<"delta">> => D1}], S1};
        _ ->
            {[restore_json(J, S#rs.map)], S}
    end;
ev(responses, #{<<"type">> := T} = J, #rs{carry = C} = S) ->
    case binary:longest_common_suffix([T, <<".done">>]) of
        5 ->
            DT = <<(binary:part(T, 0, byte_size(T) - 5))/binary, ".delta">>,
            F = resp_field(DT, J),
            case maps:take(F, C) of
                {Tail, C1} when Tail =/= <<>> ->
                    Ev = (maps:with([<<"item_id">>, <<"output_index">>, <<"content_index">>, <<"summary_index">>,
                                     <<"sequence_number">>], J))#{<<"type">> => DT, <<"delta">> => Tail},
                    {[Ev, restore_json(J, S#rs.map)], S#rs{carry = C1}};
                _ ->
                    {[restore_json(J, S#rs.map)], S#rs{carry = maps:remove(F, C)}}
            end;
        _ ->
            {[restore_json(J, S#rs.map)], S}
    end;
ev(_, J, S) ->
    {[restore_json(J, S#rs.map)], S}.

resp_field(T, J) ->
    {T, maps:with([<<"item_id">>, <<"output_index">>, <<"content_index">>, <<"summary_index">>], J)}.

resp_mode(T) ->
    case binary:match(T, <<"arguments">>) of
        nomatch -> plain;
        _ -> json
    end.

oa_choice(#{<<"index">> := I} = Ch, S0) ->
    Delta0 = maps:get(<<"delta">>, Ch, #{}),
    {Delta1, S1} =
        case is_map(Delta0) of
            false -> {Delta0, S0};
            true ->
                {D1, Sa} = lists:foldl(
                             fun(K, {D, Sx}) ->
                                     case D of
                                         #{K := T} when is_binary(T) ->
                                             {T1, Sy} = text({I, K}, T, plain, Sx),
                                             {D#{K => T1}, Sy};
                                         _ -> {D, Sx}
                                     end
                             end, {Delta0, S0}, [<<"content">>, <<"reasoning_content">>]),
                case D1 of
                    #{<<"tool_calls">> := TCs} when is_list(TCs) ->
                        {TCs1, Sb} = lists:mapfoldl(
                                       fun(#{<<"index">> := J, <<"function">> := #{<<"arguments">> := A} = Fn} = TC, Sx)
                                             when is_binary(A) ->
                                               {A1, Sy} = text({I, tool, J}, A, json, Sx),
                                               {TC#{<<"function">> => Fn#{<<"arguments">> => A1}}, Sy};
                                          (TC, Sx) -> {TC, Sx}
                                       end, Sa, TCs),
                        {D1#{<<"tool_calls">> => TCs1}, Sb};
                    _ -> {D1, Sa}
                end
        end,
    case maps:get(<<"finish_reason">>, Ch, null) of
        null -> {Ch#{<<"delta">> => Delta1}, S1};
        _ when is_map(Delta1) ->
            {Delta2, S2} = oa_flush(I, Delta1, S1),
            {Ch#{<<"delta">> => Delta2}, S2};
        _ -> {Ch, S1}
    end;
oa_choice(Ch, S) ->
    {Ch, S}.

%% 选项 I 结束：把暂存的尾巴拼进 delta
oa_flush(I, Delta0, #rs{carry = C} = S) ->
    Mine = [K || K <- maps:keys(C), element(1, K) =:= I],
    Delta = lists:foldl(
              fun({_, K} = Key, D) ->
                      case maps:get(Key, C) of
                          <<>> -> D;
                          Tail -> D#{K => <<(case D of #{K := X} when is_binary(X) -> X; _ -> <<>> end)/binary, Tail/binary>>}
                      end;
                 ({_, tool, J} = Key, D) ->
                      case maps:get(Key, C) of
                          <<>> -> D;
                          Tail ->
                              TCs = maps:get(<<"tool_calls">>, D, []),
                              TCs1 = case [X || #{<<"index">> := Jx} = X <- TCs, Jx =:= J] of
                                         [] -> TCs ++ [#{<<"index">> => J, <<"function">> => #{<<"arguments">> => Tail}}];
                                         _ -> [case X of
                                                   #{<<"index">> := J, <<"function">> := Fn} ->
                                                       X#{<<"function">> => Fn#{<<"arguments">> => <<(maps:get(<<"arguments">>, Fn, <<>>))/binary, Tail/binary>>}};
                                                   _ -> X
                                               end || X <- TCs]
                                     end,
                              D#{<<"tool_calls">> => TCs1}
                      end
              end, Delta0, Mine),
    {Delta, S#rs{carry = maps:without(Mine, C)}}.

%% 字段的一个分片：拼上暂存部分、还原、留下可能是占位符开头的尾巴
text(Field, Text, Mode, #rs{map = Map, carry = C} = S) ->
    Full = <<(maps:get(Field, C, <<>>))/binary, Text/binary>>,
    {Out, Keep} = split_tail(restore(Full, Map, Mode), Map),
    {Out, S#rs{carry = C#{Field => Keep}}}.

%% 末尾若是占位符前缀的一部分（如 "[["、"[[LG_API_K"、"[[LG_EMPLOYEE_ID_12"、"[[LG_EMAIL_12]"），留到下一片
split_tail(B, Map) ->
    Fakes = [K || K <- maps:keys(Map), byte_size(K) >= byte_size(?PH_START)
                                      andalso binary:part(K, 0, byte_size(?PH_START)) =/= ?PH_START],
    %% 类型名至多 32 字（自定义类型至多 16），"_" + 编号 + "]]"；替身以上限取最长
    Max = max(byte_size(?PH_START) + 32 + 12, lists:max([byte_size(F) || F <- Fakes] ++ [1])),
    From = max(0, byte_size(B) - Max),
    Placeholder = [P || {P, _} <- binary:matches(B, <<"[[">>, [{scope, {From, byte_size(B) - From}}])
                              ++ last_bracket(B),
                        possible_prefix(binary:part(B, P, byte_size(B) - P))],
    Starts = Placeholder ++ fake_prefix(B, Fakes, From),
    case lists:min(Starts ++ [byte_size(B)]) of
        P when P =:= byte_size(B) -> {B, <<>>};
        P -> {binary:part(B, 0, P), binary:part(B, P, byte_size(B) - P)}
    end.

%% 末尾是任一替身的真前缀就扣下（PRIVATE_KEY 可达数 KB，上限就是最长替身）
fake_prefix(_B, [], _From) -> [];
fake_prefix(B, Fakes, From) ->
    [P || F <- Fakes, P <- prefix_start(B, F, From), P < byte_size(B)].

prefix_start(B, F, From) ->
    N = byte_size(F),
    [P || P <- lists:seq(max(0, byte_size(B) - N), byte_size(B) - 1), P >= From,
          binary:part(B, P, byte_size(B) - P) =:= binary:part(F, 0, byte_size(B) - P)].

%% 单独一个 "[" 在末尾
last_bracket(B) when byte_size(B) > 0 ->
    case binary:last(B) of
        $[ -> [{byte_size(B) - 1, 1}];
        _ -> []
    end;
last_bracket(_) -> [].

possible_prefix(Tail) ->
    P = ?PH_START,
    case byte_size(Tail) =< byte_size(P) of
        true -> binary:part(P, 0, byte_size(Tail)) =:= Tail;
        false ->
            case binary:part(Tail, 0, byte_size(P)) =:= P of
                true ->
                    Rest = binary:part(Tail, byte_size(P), byte_size(Tail) - byte_size(P)),
                    %% 类型名（大写字母开头，可带数字 / "_"）、"_"、编号，可能还差结尾的 "]]"；"]" 只能跟在编号后面
                    re:run(Rest, "^(?:[A-Z][A-Z0-9_]{0,40}|[A-Z][A-Z0-9_]*_\\d{1,9}\\])?$") =/= nomatch;
                false -> false
            end
    end.
