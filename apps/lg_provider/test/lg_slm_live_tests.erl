%% 真机：对着跑着的 llama-server 走 lg_slm / lg_slm_ner / lg_redact 的真实路径。
%% 设了 LG_SLM_LIVE_URL（如 http://127.0.0.1:4002）才跑；打印每题的概率与耗时、意图准确率与识别的查准 / 查全，
%% 用来比较模型（0.8B / 2B）与定 slm_min_prob。断言放得宽：这是评估，不是回归判据。
-module(lg_slm_live_tests).

-include_lib("eunit/include/eunit.hrl").

-define(INTENTS, [<<"编程：写代码、改代码、调试报错"/utf8>>,
                  <<"翻译：把一段文字译成另一种语言"/utf8>>,
                  <<"闲聊：问候、寒暄、随便聊聊"/utf8>>]).

%% {消息, 期望（1..3，0 = 都不是）}
intent_cases() ->
    [{<<"帮我把这个 Python 函数改成异步的"/utf8>>, 1},
     {<<"这段报错 KeyError: 'id' 是什么原因"/utf8>>, 1},
     {<<"写一个快速排序的 Erlang 实现"/utf8>>, 1},
     {<<"git rebase 之后冲突了怎么解决"/utf8>>, 1},
     {<<"为什么我的 React 组件一直重复渲染"/utf8>>, 1},
     {<<"SELECT 语句加了索引还是很慢，帮我看看"/utf8>>, 1},
     {<<"Fix this: TypeError: cannot read properties of undefined"/utf8>>, 1},
     {<<"把这段 Java 改写成 Kotlin"/utf8>>, 1},
     {<<"把下面这句翻成英文：今天的会议推迟到下午三点"/utf8>>, 2},
     {<<"Translate to Chinese: the quick brown fox jumps over the lazy dog"/utf8>>, 2},
     {<<"请将这段日文翻译成中文：お疲れ様でした"/utf8>>, 2},
     {<<"「人工智能」用法语怎么说"/utf8>>, 2},
     {<<"帮我把这封邮件译成德语，语气正式一点"/utf8>>, 2},
     {<<"你好呀，今天过得怎么样"/utf8>>, 3},
     {<<"早上好！周末有什么安排吗"/utf8>>, 3},
     {<<"哈哈哈你太逗了"/utf8>>, 3},
     {<<"最近好累啊，随便陪我聊聊吧"/utf8>>, 3},
     {<<"hi there, how's it going"/utf8>>, 3},
     {<<"北京明天的天气预报是多少度"/utf8>>, 0},
     {<<"推荐几本关于明朝历史的书"/utf8>>, 0},
     {<<"一斤猪肉多少钱比较正常"/utf8>>, 0},
     {<<"帮我规划一下去成都三天的行程"/utf8>>, 0},
     {<<"感冒了吃什么药好得快"/utf8>>, 0},
     {<<"给我讲讲相对论的基本思想"/utf8>>, 0}].

%% {文字, 应该认出的实体}（只看 PERSON / ADDRESS；城市、公司、产品、时间都不该出来）
ner_cases() ->
    U = fun unicode:characters_to_binary/1,
    [{U("请把合同寄给王建国，地址是上海市徐汇区漕溪北路28号，他的同事李娜也会签收。明天下午联系我。"),
      [{<<"PERSON">>, U("王建国")}, {<<"PERSON">>, U("李娜")}, {<<"ADDRESS">>, U("上海市徐汇区漕溪北路28号")}]},
     {U("昨天和张伟、刘洋一起吃饭，聊到了新项目。"), [{<<"PERSON">>, U("张伟")}, {<<"PERSON">>, U("刘洋")}]},
     {U("快递到杭州市西湖区文三路90号东部软件园2号楼"), [{<<"ADDRESS">>, U("杭州市西湖区文三路90号东部软件园2号楼")}]},
     {U("Please forward the invoice to John Smith before Friday."), [{<<"PERSON">>, U("John Smith")}]},
     {U("我们下个月去成都出差，住在万达酒店，用阿里云部署服务。"), []},
     {U("这个 bug 在 Chrome 和 Safari 上都能复现，Windows 没问题。"), []},
     {U("小陈说他周三请假，让老周帮忙盯一下上线。"), [{<<"PERSON">>, U("小陈")}, {<<"PERSON">>, U("老周")}]},
     {U("公司在深圳南山区，具体是科技园南区高新南七道12号。"), [{<<"ADDRESS">>, U("科技园南区高新南七道12号")}]}].

live_test_() ->
    case os:getenv("LG_SLM_LIVE_URL") of
        false -> [];
        Url ->
            {setup,
             fun() ->
                     Dir = lg_core_test_util:start(),
                     ok = lg_config:set(slm_url, list_to_binary(Url)),
                     {ok, _} = application:ensure_all_started(lg_provider),
                     Dir
             end,
             fun(Dir) -> lg_core_test_util:stop(Dir) end,
             [{timeout, 600, fun intents/0},
              {timeout, 600, fun ner/0},
              {timeout, 300, fun redact_path/0}]}
    end.

intents() ->
    Rows = [begin
                T0 = erlang:monotonic_time(millisecond),
                {ok, Got, Reply} = lg_slm:classify(?INTENTS, Text, 30000, 0.0),
                Ms = erlang:monotonic_time(millisecond) - T0,
                io:format(user, "~n  [~p→~p] ~5.. Bms  ~ts  | ~ts", [Want, Got, Ms, Reply, Text]),
                {Want, Got, top_prob(Reply), Ms}
            end || {Text, Want} <- intent_cases()],
    N = length(Rows),
    Acc = fun(Min) -> length([x || {W, G, P, _} <- Rows, W =:= (if P >= Min -> G; true -> 0 end)]) end,
    Mss = lists:sort([Ms || {_, _, _, Ms} <- Rows]),
    io:format(user, "~n  intent accuracy: argmax ~p/~p · min_prob 0.4 ~p/~p · 0.5 ~p/~p · 0.6 ~p/~p · 0.7 ~p/~p"
                    " · p50 ~p ms · max ~p ms~n",
              [Acc(0.0), N, Acc(0.4), N, Acc(0.5), N, Acc(0.6), N, Acc(0.7), N,
               lists:nth(N div 2, Mss), lists:last(Mss)]),
    ?assert(Acc(0.0) >= N div 2).

%% Reply 开头「iN 0.91」/「other 0.63」里的概率
top_prob(Reply) ->
    [_, P | _] = binary:split(Reply, [<<" ">>, <<"（"/utf8>>], [global]),
    binary_to_float(P).

ner() ->
    Rows = [begin
                T0 = erlang:monotonic_time(millisecond),
                {ok, Got} = lg_slm_ner:entities([Text], 60000),
                Ms = erlang:monotonic_time(millisecond) - T0,
                Tp = [E || E <- Got, lists:member(E, Want)],
                io:format(user, "~n  ~5.. Bms  got: ~ts~n         want: ~ts",
                          [Ms, fmt(Got), fmt(Want)]),
                {length(Tp), length(Got), length(Want), Ms}
            end || {Text, Want} <- ner_cases()],
    Tp = lists:sum([T || {T, _, _, _} <- Rows]),
    Got = lists:sum([G || {_, G, _, _} <- Rows]),
    Want = lists:sum([W || {_, _, W, _} <- Rows]),
    Mss = lists:sort([Ms || {_, _, _, Ms} <- Rows]),
    io:format(user, "~n  ner: precision ~p/~p · recall ~p/~p · p50 ~p ms · max ~p ms~n",
              [Tp, Got, Tp, Want, lists:nth(length(Mss) div 2, Mss), lists:last(Mss)]),
    ?assert(Tp * 2 >= Want).

fmt([]) -> <<"-">>;
fmt(Es) -> lists:join(<<" | ">>, [[K, ":", V] || {K, V} <- Es]).

%% 整条脱敏：系统提示里同一个名字也被换掉；回复里的占位符能还原；第二次命中缓存
redact_path() ->
    {Text, _} = hd(ner_cases()),
    {ok, Ents} = lg_slm_ner:entities([Text], 60000),
    Body = #{<<"messages">> => [#{<<"role">> => <<"system">>, <<"content">> => <<"客户：王建国"/utf8>>},
                                #{<<"role">> => <<"user">>, <<"content">> => Text}]},
    {Masked, Map} = lg_redact:scan(Body, lg_redact:rules() ++ lg_redact:entity_rules(Ents)),
    Blob = iolist_to_binary(json:encode(Masked)),
    io:format(user, "~n  masked: ~ts~n", [Blob]),
    ?assertEqual(nomatch, binary:match(Blob, <<"王建国"/utf8>>)),
    [Ph | _] = [P || {P, V} <- maps:to_list(Map), V =:= <<"王建国"/utf8>>],
    ?assertEqual(<<"好的，已寄给王建国"/utf8>>, lg_redact:restore(<<"好的，已寄给"/utf8, Ph/binary>>, Map)),
    T1 = erlang:monotonic_time(millisecond),
    {ok, Ents} = lg_slm_ner:entities([Text], 60000),
    ?assert(erlang:monotonic_time(millisecond) - T1 < 50).
