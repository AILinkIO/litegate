# T35 — 本地小模型：意图判断与脱敏识别

设计：[D07](../designs/D07-local-small-model.md)

- [x] 依赖 beamai_extra v2.4.1 的 beamai_privacy（git_subdir；本地联调可用 _checkouts）
- [x] lg_slm：意图判断（单选题 + logprobs）、ner_chat（beamai_privacy_llama 的 chat_fun，走 lg_http）
- [x] lg_slm_ner：识别进程（lg_provider_sup 下），entities/1,2，时间词过滤
- [x] lg_redact：带类型占位符、字面实体规则、user_texts/2、流式扣留按公共开头
- [x] lg_web_llm：脱敏前先问小模型；超时按规则，出错 503
- [x] lg_rules / lg_options：intent_engine = slm
- [x] 运行参数 slm_* / redact_ner*，指标 litegate_redact_ner_total
- [x] 控制台：规则编辑器「本地小模型」、运行参数分组与说明、Key / 路由脱敏提示、英文翻译
- [x] Docker：decision/slm/Dockerfile（llama.cpp v1.1.0 源码编译）、download-model.sh、compose slm profile
- [x] 文档：configuration / routing（中英）、README（中英）、CHANGELOG（中英）
- [x] 测试：lg_slm_tests、lg_redact_tests 扩充、lg_web_llm_tests（redaction_ner、slm_intent）、
      lg_slm_live_tests（LG_SLM_LIVE_URL 才跑，已对 .13 上的容器跑过）

## 第二版（D07 §13，已实现、未提交）

- [x] beamai_extra：beamai_privacy_llama:detect/3 接选项 map（on_timeout => error 回 {error, {timeout, N}}）⇒ v2.4.1（已发布，rebar.lock 已更新）
- [x] 运行参数 redact_ner_on_fail（rules | block，缺省 rules）：lg_web_llm 超时 / 出错统一按开关；block 回 503 + Retry-After
- [x] 2B 缺省：Dockerfile / compose / download-model.sh；slm_min_prob 0.6；redact_ner_timeout_ms 3000
- [x] lg_slm_ner 启动预热（每个槽一次，slm_url 从空变有值时也做）
- [x] 指标 litegate_redact_ner_total 加 timeout 与 action 标签；告警事件 redact_ner_failed（已做）
- [x] 控制台：redact_ner_on_fail 下拉框与说明、中英文；文档与 CHANGELOG（注明出错时缺省改为按规则放行）
- [x] 测试：开关两档 × 超时 / 出错；超时后重试命中缓存放行（预热没有专门的单测：识别进程启动时会跑，真机测试里验证过首次识别 3.3 s ⇒ 1.5 s）
- [ ] 用请求日志做正式评估集，标定 slm_min_prob

## 1.4.0 之后的修订（D07 §15）

- [x] 小模型总开关 slm_enabled（缺省关）；slm_url 缺省 http://slm:4002；lg_slm:enabled/0 统一判断
- [x] laya_url 缺省 http://laya:4001；compose 新增 laya 服务（--profile laya）
- [x] 规则编辑器「判断方式」改成单选框；没开的本地判断方式置灰不可选（已选的保留并提示）
- [x] 文档 / CHANGELOG 1.4.1 / litegate.env.example；测试（开关关着时不发请求、路由不再问小模型）
