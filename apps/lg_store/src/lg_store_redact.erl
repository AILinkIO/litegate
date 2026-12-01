%% @doc 脱敏记录与统计（脱敏中心 P2，designs/D08-redaction-center.md §6）。
%%
%% - 按请求：请求日志的 redaction 字段（lg_web_llm_log）+ 索引 $x；计数进用量小时行（lg_store:record/2 的 redact_delta）
%% - 按值（脱敏设置 record 开着时）：redact cask 里每个被遮的值一行，**不存原值**：类型、开头、长度、
%%   值摘要（lg_crypto:mac/2，主密钥派生）、出现在几次请求里、首次 / 最近时间、最近一次的 Key / 上游；
%%   保留天数同请求日志，条数上限 MAX_VALUES（满了删最久没出现的，lg_store_janitor）
-module(lg_store_redact).

-export([record_values/2, head/2, summary/1, values/1, max_values/0]).

-define(PURPOSE, <<"litegate/redact-value/v1">>).
-define(MAX_VALUES, 100000).
-define(TOP, 8).
-define(DEFAULT_LIMIT, 50).
-define(MAX_LIMIT, 200).

-spec max_values() -> pos_integer().
max_values() -> ?MAX_VALUES.

%%====================================================================
%% 写
%%====================================================================

%% @doc 记一次请求里被遮的值 [{类型, 原值}]；Meta：ts、key_id、credential、route、model（可缺）
-spec record_values([{binary(), binary()}], map()) -> ok.
record_values([], _Meta) ->
    ok;
record_values(Values, Meta) ->
    Ts = maps:get(ts, Meta, lg_time:now_ms()),
    Last = maps:with([key_id, credential, route, model], Meta),
    lg_store_writer:values(
      [{lg_crypto:mac(?PURPOSE, [K, 0, V]),
        Last#{kind => K, head => head(K, V), len => string:length(V), count => 1, first_ts => Ts, last_ts => Ts}}
       || {K, V} <- lists:usort(Values), is_binary(K), is_binary(V)]).

%% @doc 值的开头（列表里辨认用）：密钥类留前缀（sk-、ghp_ 之类，至多 4 个字符、至多四分之一），其余留第 1 个字
-spec head(binary(), binary()) -> binary().
head(Kind, V) ->
    N = case lists:member(Kind, [<<"API_KEY">>, <<"JWT">>, <<"PRIVATE_KEY">>]) of
            true -> max(1, min(4, string:length(V) div 4));
            false -> 1
        end,
    unicode:characters_to_binary(string:slice(V, 0, N)).

%%====================================================================
%% 读
%%====================================================================

%% @doc 总览：Q 的 from / to（毫秒）。返回
%%   total（遮掉几处）、requests（有命中的请求）、warned（只提醒几处）、values（这段时间出现过的不同的值，按值记录开着时）、
%%   by_type / by_warned / by_source（#{名 => 次数}）、by_day（[#{day, total, requests}]）、
%%   by_key / by_credential（前 8 名 [#{id, total}] + 其余合计 other）、flows（Key → 上游凭证 / 模型）
-spec summary(map()) -> map().
summary(Q) ->
    lg_store:flush(),
    Now = lg_time:now_ms(),
    To = maps:get(to, Q, Now + 1),
    From = maps:get(from, Q, To - 7 * 86400000),
    Totals = fold_usage(lg_store_keys:usage_kind_bounds(total, From, To),
                        fun(<<16#FF, 0, Hour:32>>, C, Acc) -> [{Hour, C} | Acc] end, []),
    Day = fun(Hour) -> (Hour div 24) * 86400000 end,
    {Types, Warned, Sources, Days} =
        lists:foldl(fun({Hour, C}, {T0, W0, S0, D0}) ->
                            R = rx(C),
                            Total = lists:sum(maps:values(maps:get(rx, R))),
                            Req = maps:get(req, R),
                            D1 = case Total + Req of
                                     0 -> D0;
                                     _ -> maps:update_with(Day(Hour), fun({A, B}) -> {A + Total, B + Req} end, {Total, Req}, D0)
                                 end,
                            {add(T0, maps:get(rx, R)), add(W0, maps:get(rxw, R)), add(S0, maps:get(rxs, R)), D1}
                    end, {#{}, #{}, #{}, #{}}, Totals),
    FlowTo = maps:get(flow_to, Q, credential),
    {ByKey, ByCred, FromN, ToN, Edges} =
        fold_usage(lg_store_keys:usage_bounds(From, To),
                                 fun(<<_:32, DimsBin/binary>>, C, {K0, C0, F0, T0, E0} = Acc) ->
                                         case binary_to_term(DimsBin) of
                                             {KeyId, _User, _Route, Cred, Model} ->
                                                 case lists:sum(maps:values(maps:get(rx, rx(C)))) of
                                                     0 -> Acc;
                                                     N ->
                                                         Target = case FlowTo of model -> Model; _ -> Cred end,
                                                         {bump(KeyId, N, K0), bump(Cred, N, C0),
                                                          bump(KeyId, N, F0), bump(Target, N, T0),
                                                          bump({KeyId, Target}, N, E0)}
                                                 end;
                                             _ -> Acc
                                         end
                                 end, {#{}, #{}, #{}, #{}, #{}}),
    #{total => lists:sum(maps:values(Types)),
      requests => lists:sum([R || _ := {_, R} <- Days]),
      warned => lists:sum(maps:values(Warned)),
      values => distinct_values(From, To),
      by_type => Types, by_warned => Warned, by_source => Sources,
      by_day => [#{day => D, total => T, requests => R} || {D, {T, R}} <- lists:sort(maps:to_list(Days))],
      by_key => top(ByKey), by_credential => top(ByCred),
      flows => flows(FromN, ToN, Edges, FlowTo),
      from => From, to => To}.

%% 一行计数里的脱敏部分
rx(C) ->
    maps:fold(fun({rx, req}, N, A) -> A#{req := maps:get(req, A) + N};
                 ({rx, K}, N, A) -> A#{rx := bump(K, N, maps:get(rx, A))};
                 ({rxw, K}, N, A) -> A#{rxw := bump(K, N, maps:get(rxw, A))};
                 ({rxs, K}, N, A) -> A#{rxs := bump(atom_to_binary(K), N, maps:get(rxs, A))};
                 (_, _, A) -> A
              end, #{rx => #{}, rxw => #{}, rxs => #{}, req => 0}, C).

bump(undefined, N, M) -> bump(<<>>, N, M);
bump(K, N, M) -> maps:update_with(K, fun(X) -> X + N end, N, M).

add(A, B) -> maps:merge_with(fun(_, X, Y) -> X + Y end, A, B).

top(M) ->
    Sorted = lists:sort(fun({_, A}, {_, B}) -> A >= B end, maps:to_list(M)),
    {Top, Rest} = lists:split(min(?TOP, length(Sorted)), Sorted),
    #{top => [#{id => Id, total => N} || {Id, N} <- Top], other => lists:sum([N || {_, N} <- Rest])}.

%% Key → 上游的连线：两侧各前 8 个节点，其余并成「其他」；连线按同一对合计
flows(FromN, ToN, Edges, FlowTo) ->
    FromKeep = keep_nodes(FromN),
    ToKeep = keep_nodes(ToN),
    Links = [#{from => node(Id, FromKeep), to => node(To, ToKeep), total => N}
             || {{Id, To}, N} <- maps:to_list(Edges)],
    #{to => atom_to_binary(FlowTo),
      links => lists:sort(fun compare_link/2,
                          lists:foldl(fun merge_link/2, [], Links)),
      other => #{from => side_other(FromN, FromKeep), to => side_other(ToN, ToKeep)}}.

keep_nodes(N) ->
    Top = maps:get(top, top(N)),
    maps:from_list([{Id, true} || #{id := Id} <- Top]).

node(Id, Keep) -> case maps:is_key(Id, Keep) of true -> Id; false -> <<"other">> end.

compare_link(#{total := A}, #{total := B}) when A =/= B -> A >= B;
compare_link(#{from := A}, #{from := B}) when A =/= B -> A =< B;
compare_link(#{to := A}, #{to := B}) -> A =< B.

side_other(N, Keep) -> lists:sum([V || {Id, V} <- maps:to_list(N), not maps:is_key(Id, Keep)]).

merge_link(#{from := F, to := T, total := N}, Acc) ->
    case lists:splitwith(fun(#{from := F0, to := T0}) -> F0 =/= F orelse T0 =/= T end, Acc) of
        {Before, [M | After]} -> Before ++ [M#{total => maps:get(total, M) + N}] ++ After;
        {Before, []} -> Before ++ [#{from => F, to => T, total => N}]
    end.

fold_usage(Bounds, Fun, Acc0) ->
    case bitcask:range_fold(h(usage), Bounds, [], fun(K, V, _Ts, _Ord, Acc) -> Fun(K, binary_to_term(V), Acc) end, Acc0) of
        {error, R} -> error({store_range, R});
        Acc -> Acc
    end.

%% 这段时间里最近出现过的不同的值（按值记录的最近出现键在 [From, To) 内的条数）
distinct_values(From, To) ->
    case bitcask:range_fold(h(redact), lg_store_keys:recent_bounds(From, To), [], fun(_, _, _, _, N) -> N + 1 end, 0) of
        {error, R} -> error({store_range, R});
        N -> N
    end.

%% @doc 按值列表（最近出现新→旧）：Q 的 kind（类型）、q（按开头前缀，不分大小写）、cursor（上一页最后一条的 id）、limit。
%% 每项：id（摘要前 16 个十六进制字符）、kind、head、len、count、first_ts、last_ts、key_id、credential、route、model
-spec values(map()) -> #{items := [map()], next_cursor := binary() | null}.
values(Q) ->
    lg_store:flush(),
    Limit = max(1, min(maps:get(limit, Q, ?DEFAULT_LIMIT), ?MAX_LIMIT)),
    Kind = maps:get(kind, Q, undefined),
    Prefix = case maps:get(q, Q, undefined) of
                 P when is_binary(P), P =/= <<>> -> string:casefold(P);
                 _ -> undefined
             end,
    H = h(redact),
    Lo = case maps:get(cursor, Q, undefined) of
             C when is_binary(C) ->
                 case cursor_key(H, C) of
                     undefined -> <<$a>>;
                     K -> <<K/binary, 0>>
                 end;
             _ -> <<$a>>
         end,
    Fun = fun(K, _V, _Ts, _Ord, {N, Acc}) ->
                  D = lg_store_keys:recent_sid(K),
                  case bitcask:get(H, lg_store_keys:value_key(D)) of
                      {ok, Bin} ->
                          R = binary_to_term(Bin),
                          case (Kind =:= undefined orelse maps:get(kind, R) =:= Kind)
                              andalso (Prefix =:= undefined orelse string:prefix(string:casefold(maps:get(head, R)), Prefix) =/= nomatch
                                       orelse string:prefix(Prefix, string:casefold(maps:get(head, R))) =/= nomatch) of
                              true when N =:= Limit -> throw({done, Acc, true});
                              true -> {N + 1, [R#{id => id(D)} | Acc]};
                              false -> {N, Acc}
                          end;
                      not_found -> {N, Acc}
                  end
          end,
    {Items, More} = try bitcask:range_fold(H, {Lo, <<$b>>}, [], Fun, {0, []}) of
                        {error, R} -> error({store_range, R});
                        {_, Acc} -> {lists:reverse(Acc), false}
                    catch
                        throw:{done, Acc, M} -> {lists:reverse(Acc), M}
                    end,
    #{items => Items,
      next_cursor => case More of
                         true -> maps:get(id, lists:last(Items));
                         false -> null
                     end}.

id(D) -> binary:encode_hex(binary:part(D, 0, 8), lowercase).

%% 游标（摘要前缀）⇒ 它的最近出现键（按 id 找回记录取 last_ts）
cursor_key(H, Id) ->
    try binary:decode_hex(Id) of
        P when byte_size(P) =:= 8 ->
            %% 摘要前 8 字节相同的值实际上只有一个；有多个时取第一个
            Fun = fun(<<$v, D/binary>>, V, _Ts, _Ord, undefined) ->
                          lg_store_keys:recent_key(maps:get(last_ts, binary_to_term(V)), D);
                     (_K, _V, _Ts, _Ord, Acc) ->
                          Acc
                  end,
            case bitcask:range_fold(H, {<<$v, P/binary>>, <<$v, P/binary, (binary:copy(<<255>>, 25))/binary>>}, [], Fun, undefined) of
                K when is_binary(K) -> K;
                _ -> undefined
            end;
        _ -> undefined
    catch
        _:_ -> undefined
    end.

h(Cask) ->
    lg_store_handles:handle(Cask).
