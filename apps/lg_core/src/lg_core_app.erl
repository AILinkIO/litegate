-module(lg_core_app).
-behaviour(application).

-export([start/2, stop/1]).

start(_StartType, _StartArgs) ->
    case lg_crypto:init() of
        ok ->
            case lg_schema:init() of
                ok ->
                    %% LITEGATE_<参数> 的非法值在启动日志里各报一条（读取时忽略、回落到默认值）
                    ok = lg_config:check_env(),
                    lg_core_sup:start_link();
                {error, Reason} -> {error, {schema, Reason}}
            end;
        {error, Reason} ->
            {error, {crypto, Reason}}
    end.

stop(_State) ->
    ok.
