%% @doc 路由与上游错误的客户端响应映射：HTTP 状态、协议错误类型、消息与 Retry-After。
%% 上游错误带报错解释（T37 / D10，lg_llm_explain）：语言取本进程 lg_llm_explain:put_lang/1 记下的（缺省英文）。
-module(lg_web_llm_error).

-include_lib("lg_core/include/lg_core.hrl").

-export([response/3, stream_error/3, retry_after/1, explain_ctx/1]).

%% {Status, Type, Message | {raw, Body}}
response(_F, route_not_found, Out) ->
    {404, <<"not_found_error">>,
     <<"The model `", (maps:get(model, Out, maps:get(route, Out)))/binary, "` does not exist">>};
response(_F, route_forbidden, Out) ->
    {403, <<"permission_error">>,
     <<"This API key cannot access model `", (maps:get(route, Out))/binary, "`">>};
response(_F, {rate_limited, Reason, Scope, _}, _Out) ->
    {429, <<"rate_limit_error">>,
     iolist_to_binary(["Rate limit exceeded (", atom_to_binary(Reason), ") for ", scope_text(Scope)])};
response(F, {budget_exceeded, Scope, _}, _Out) ->
    %% OpenAI 客户端识别 insufficient_quota
    Type = case F of openai -> <<"insufficient_quota">>; anthropic -> <<"rate_limit_error">> end,
    {429, Type, iolist_to_binary(["Budget exceeded for ", scope_text(Scope)])};
response(_F, {unsupported_operation, Op}, Out) ->
    {400, <<"invalid_request_error">>,
     <<"Model `", (maps:get(route, Out))/binary, "` does not support ", Op/binary>>};
response(F, {plan_exhausted, _}, _Out) ->
    Type = case F of openai -> <<"insufficient_quota">>; _ -> <<"rate_limit_error">> end,
    {429, Type, <<"Subscription plan quota exhausted for all upstreams of this model">>};
response(_F, {middleware_rejected, Status, Msg}, _Out) ->
    Type = case Status of
               401 -> <<"authentication_error">>;
               403 -> <<"permission_error">>;
               429 -> <<"rate_limit_error">>;
               S when S >= 500 -> <<"api_error">>;
               _ -> <<"invalid_request_error">>
           end,
    {Status, Type, Msg};
response(_F, no_available_target, Out) ->
    Msg = <<"No available upstream for this model">>,
    case lg_llm_explain:enabled() of
        true ->
            Note = lg_llm_explain:text({no_target, #{route => maps:get(route, Out, undefined)}},
                                       lg_llm_explain:current_lang()),
            {503, <<"api_error">>, <<Msg/binary, "\nlitegate: ", Note/binary>>};
        false ->
            {503, <<"api_error">>, Msg}
    end;
response(F, #{} = Err, Out) ->
    {Status, Body} = lg_llm_error:to_client(F, same_protocol(F, Out), Err, explain_ctx(Out)),
    {Status, undefined, {raw, Body}}.

%% @doc 已发 200 之后（开流前保活）所有候选都失败：错误帧的 {Type, Message}。
%% 上游错误带解释、type 按 kind；error_explain 关闭时同原来（api_error + 原 message）。
-spec stream_error(atom(), term(), map()) -> {binary(), binary()}.
stream_error(F, #{message := M} = Err, Out) ->
    case lg_llm_explain:enabled() of
        true -> {lg_llm_explain:client_type(F, Err), lg_llm_explain:message(Err, explain_ctx(Out))};
        false -> {<<"api_error">>, M}
    end;
stream_error(F, Err, Out) ->
    case response(F, Err, Out) of
        {_, Type, Msg} when is_binary(Msg) -> {Type, Msg};
        _ -> {<<"api_error">>, <<"Upstream error">>}
    end.

%% @doc 报错解释的上下文：语言、命中的凭证名与 base_url 主机、上游模型、路由名、各候选的失败原因（D10 §6 汇总）。
-spec explain_ctx(map()) -> lg_llm_explain:ctx().
explain_ctx(Out) ->
    Base0 = #{lang => lg_llm_explain:current_lang(), attempts => failed_attempts(maps:get(attempts, Out, []))},
    Base = case maps:find(route, Out) of
               {ok, R} when is_binary(R) -> Base0#{route => R};
               _ -> Base0
           end,
    Ctx = case maps:find(upstream_model, Out) of
              {ok, M} when is_binary(M) -> Base#{upstream_model => M};
              _ -> Base
          end,
    case maps:find(credential, Out) of
        {ok, CId} ->
            case lg_credentials:get(CId) of
                {ok, #lg_credential{name = Name, base_url = Url}} ->
                    Ctx#{name => Name, host => url_host(Url)};
                _ -> Ctx
            end;
        error -> Ctx
    end.

failed_attempts(As) when is_list(As) ->
    [#{kind => maps:get(kind, A, undefined), message => maps:get(message, A, <<>>), name => cred_name(maps:get(credential, A, undefined))}
     || A <- As, is_map(A), maps:get(ok, A, true) =:= false];
failed_attempts(_) ->
    [].

cred_name(undefined) -> undefined;
cred_name(CId) ->
    case lg_credentials:get(CId) of
        {ok, #lg_credential{name = N}} -> N;
        _ -> undefined
    end.

url_host(Url) ->
    try uri_string:parse(Url) of
        #{host := H, port := P} -> <<(iolist_to_binary(H))/binary, $:, (integer_to_binary(P))/binary>>;
        #{host := H} -> iolist_to_binary(H);
        _ -> undefined
    catch _:_ -> undefined
    end.

retry_after({rate_limited, _, _, Ms}) -> max(1, (Ms + 999) div 1000);
retry_after({plan_exhausted, ResetAt}) -> max(1, (ResetAt - lg_time:now_ms() + 999) div 1000);
retry_after({budget_exceeded, _, ResetAt}) -> max(1, (ResetAt - lg_time:now_ms() + 999) div 1000);
retry_after(#{retry_after_ms := Ms}) when is_integer(Ms) -> max(1, (Ms + 999) div 1000);
retry_after(_) -> undefined.

same_protocol(F, #{credential := CId}) ->
    case lg_credentials:get(CId) of
        {ok, #lg_credential{protocol = F}} -> true;
        _ -> false
    end;
same_protocol(_, _) ->
    false.

scope_text({key, _}) -> <<"this API key">>;
scope_text({user, _}) -> <<"this user">>;
scope_text({tag, T}) -> <<"tag `", T/binary, "`">>;
scope_text({route, R}) -> <<"model `", R/binary, "`">>;
scope_text({key_route, _, R}) -> <<"this API key on model `", R/binary, "`">>.
