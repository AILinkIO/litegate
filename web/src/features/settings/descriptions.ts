import { tk } from '@/i18n'

/** 运行参数说明（与 lg_config:defaults/0 对应） */
export const DESCRIPTIONS: Record<string, string> = {
  middleware_plugin_dir: tk('中间件插件目录：放编译好的 .beam（或 <应用>/ebin），在「中间件」页重新扫描后可用；空为 <data_dir>/plugins'),
  data_dir: tk('mnesia 与 bitcask 数据目录'),
  http_port: tk('HTTP 监听端口'),
  http_bind: tk('HTTP 监听地址；单机默认 127.0.0.1，容器内部署为 0.0.0.0'),
  max_body_bytes: tk('请求体上限（字节）'),
  catalog_url: tk('models.dev 数据地址'),
  catalog_sync_interval_ms: tk('自动同步模型目录的间隔（毫秒），0 为不自动同步'),
  upstream_connect_timeout_ms: tk('上游连接超时（毫秒）'),
  upstream_timeout_ms: tk('等待上游响应 / 流式数据的超时（毫秒）'),
  user_agent: tk('出站请求（上游调用、额度查询、目录同步等）的 User-Agent；凭证自定义请求头里已有 User-Agent 时以凭证为准；留空不发送'),
  route_max_attempts: tk('一次请求最多尝试的上游目标数（含回退）'),
  route_cooldown_ms: tk('上游失败后的基础冷却时长（毫秒），连续再犯翻倍；额度用尽冷却到重置时刻，余额不足冷却 30 分钟'),
  queue_limit: tk('凭证并发已满时每个凭证最多排队的请求数'),
  queue_wait_ms: tk('凭证并发已满时的最长排队时间（毫秒），超时返回 429'),
  otlp_enabled: tk('开启 OTLP 链路导出'),
  otlp_endpoint: tk('OTLP/HTTP 收集器基址（追加 /v1/traces），如 http://localhost:4318 或 Langfuse 的 https://<host>/api/public/otel'),
  otlp_headers: tk('发送时附加的请求头，k=v 逗号分隔，值可百分号编码（空格写 %20）'),
  otlp_bodies: tk('导出请求与回复内容（截断到 256KB）'),
  otlp_metrics_enabled: tk('开启 OTLP 指标导出：按周期把 /metrics 同源的计数器、直方图与 gauge 推到 otlp_endpoint 的 /v1/metrics'),
  otlp_metrics_interval_ms: tk('OTLP 指标推送周期（毫秒），最小 5000'),
  intent_timeout_ms: tk('规则路由的意图判断超时（毫秒），超时本轮照常路由'),
  timezone_offset_min: tk('规则路由「时段」条件使用的时区偏移（分钟），默认 480 即 UTC+8'),
  laya_enabled: tk('本地意图判断 Laya 全局开关：关闭后，选了「先用本地 Laya 判断」的路由直接问后备判断模型（没有后备则本轮照常路由）'),
  laya_url: tk('本地意图判断服务 Laya 的地址，缺省 http://laya:4001（docker compose 的 laya 服务，部署见 decision/laya/）；路由选择「本地 Laya」判断方式时使用'),
  laya_min_prob: tk('Laya 判断命中所需的最低概率（0–1），低于此值视为「都不是」'),
  laya_timeout_ms: tk('Laya 判断超时（毫秒），应短于 intent_timeout_ms，失败时还有时间改问后备判断模型'),
  slm_enabled: tk('本地小模型总开关（缺省关）：打开后路由可选「本地小模型」判断方式，开了脱敏的 Key / 路由还会用它识别人名 / 地址；打开前先起小模型服务'),
  slm_url: tk('本地小模型服务 llama-server 的地址，缺省 http://slm:4002（docker compose 的 slm 服务，部署见 decision/slm/）；单独部署时改成实际地址'),
  slm_model: tk('请求里带的模型名；llama-server 只加载一个模型时留空'),
  slm_min_prob: tk('本地小模型判断命中所需的最低概率（0–1），低于此值视为「都不是」；缺省 0.6 按 2B 定，用 0.8B 时建议 0.4'),
  slm_timeout_ms: tk('本地小模型意图判断超时（毫秒），应短于 intent_timeout_ms，失败时还有时间改问后备判断模型'),
  slm_concurrency: tk('同时在途的脱敏识别请求数，与 llama-server 的 -np（容器的 SLM_PARALLEL）一致'),
  decision_min_prob: tk('决策模型（System One，如百炼 decision-model-preview）判断命中所需的最低概率（0–1），低于此值视为「都不是」'),
  decision_timeout_ms: tk('决策模型判断超时（毫秒），应短于 intent_timeout_ms，失败时还有时间改问后备判断模型'),
  patience_ms: tk('所有候选都繁忙（5xx、超时、网络错误、短时限流）且客户端还没收到内容时，等待多久（毫秒）后整轮再试；0 为关闭'),
  patience_rounds: tk('整轮重试最多几轮'),
  loop_repeat: tk('流式复读检测：同一片段连续重复、或同一行在最近 2×N 行中出现 N 次即结束输出（可按路由关闭）'),
  stream_hold_ms: tk('流式请求等待上游开流超过此时长（毫秒）时，先向客户端发 200 与保活注释，避免客户端超时'),
  stream_hold_max_ms: tk('开流前等待总上限（毫秒，含排队与候选回退）：超过后不再尝试新候选，以 504 结束；0 为不限'),
  keepalive_ms: tk('流式输出中上游超过此时长（毫秒）无数据时，向客户端写保活注释'),
  probe_interval_ms: tk('上游主动探活间隔（毫秒），0 为关闭'),
  plan_poll_interval_ms: tk('订阅套餐额度查询间隔（毫秒），0 为只在请求后与手动刷新时查询'),
  alert_silence_ms: tk('告警静默期（毫秒）：模型目录同步失败在此期间内不重复通知'),
  alert_language: tk('告警通知（标题与正文）使用的语言，与界面语言无关；修改后新产生的通知立即生效'),
  record_messages: tk('记录请求消息与回复内容'),
  log_retention_days: tk('请求日志与对话内容保留天数，0 为永久'),
  usage_retention_days: tk('小时用量汇总保留天数，0 为永久'),
  backup_enabled: tk('配置自动备份：定期把配置导出快照到 <data_dir>/backups/'),
  backup_interval_h: tk('自动备份间隔（小时）'),
  backup_keep: tk('备份保留份数，超出滚动删除最旧的'),
  backup_passphrase: tk('备份加密口令（≥ 8 字节）。推荐用环境变量 LITEGATE_BACKUP_PASSPHRASE 设置，口令不随 mnesia 存储一起损坏'),
  console_auth: tk('控制台登录：关闭时（单机默认）任何能访问端口的人都可管理；开启前需先在「用户」页创建管理员'),
  session_ttl_ms: tk('控制台登录有效期（毫秒）'),
  metrics_token: tk('/metrics 抓取令牌，非空时要求 Authorization: Bearer'),
}

/** 取值固定的字符串参数：在运行参数页用下拉框编辑（label 是 tk() 原文） */
export const CHOICES: Record<string, { value: string; label: string }[]> = {
  alert_language: [{ value: 'zh', label: tk('中文') }, { value: 'en', label: 'English' }],
}

/** 运行参数分组：按 key 前缀或列表归类，未列出的放在「其他」 */
export const GROUPS: { title: string; keys: string[] }[] = [
  { title: tk('上游请求'), keys: ['upstream_connect_timeout_ms', 'upstream_timeout_ms', 'user_agent', 'route_max_attempts', 'route_cooldown_ms',
    'patience_ms', 'patience_rounds', 'queue_limit', 'queue_wait_ms', 'probe_interval_ms'] },
  { title: tk('流式'), keys: ['stream_hold_ms', 'stream_hold_max_ms', 'keepalive_ms', 'loop_repeat'] },
  { title: tk('规则路由'), keys: ['intent_timeout_ms', 'timezone_offset_min', 'laya_enabled', 'laya_url', 'laya_min_prob', 'laya_timeout_ms', 'decision_min_prob', 'decision_timeout_ms'] },
  { title: tk('本地小模型'), keys: ['slm_enabled', 'slm_url', 'slm_model', 'slm_min_prob', 'slm_timeout_ms', 'slm_concurrency'] },
  { title: tk('额度与余额'), keys: ['plan_poll_interval_ms', 'balance_poll_interval_ms'] },
  { title: tk('中间件'), keys: ['middleware_plugin_dir'] },
  { title: tk('链路导出（OTLP）'), keys: ['otlp_enabled', 'otlp_endpoint', 'otlp_headers', 'otlp_bodies', 'otlp_metrics_enabled', 'otlp_metrics_interval_ms'] },
  { title: tk('数据保留'), keys: ['record_messages', 'log_retention_days', 'usage_retention_days'] },
  { title: tk('配置备份'), keys: ['backup_enabled', 'backup_interval_h', 'backup_keep', 'backup_passphrase'] },
  { title: tk('模型目录'), keys: ['catalog_url', 'catalog_sync_interval_ms'] },
  { title: tk('告警与监控'), keys: ['alert_language', 'alert_silence_ms', 'metrics_token'] },
  { title: tk('控制台与服务'), keys: ['console_auth', 'session_ttl_ms', 'http_port', 'max_body_bytes', 'data_dir'] },
]

/** 不在运行参数页显示的参数：脱敏设置在「脱敏」页编辑（redact_config）；旧的 redact_* 已废弃，只在 redact_config 为空时用来推导 */
export const HIDDEN = new Set(['redact_config', 'redact_rules', 'redact_pii', 'redact_ner', 'redact_ner_timeout_ms', 'redact_ner_on_fail'])
