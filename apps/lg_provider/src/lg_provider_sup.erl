-module(lg_provider_sup).
-behaviour(supervisor).

-export([start_link/0, init/1]).

start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    SupFlags = #{strategy => one_for_one, intensity => 5, period => 10},
    Children = [#{id => lg_http_pool,
                  start => {lg_http_pool, start_link, []}},
                %% 脱敏的小模型识别（beamai_privacy_llama，注册名 lg_slm_ner）；没配 slm_url 时闲着
                #{id => lg_slm_ner,
                  start => {lg_slm_ner, start_link, []}}],
    {ok, {SupFlags, Children}}.
