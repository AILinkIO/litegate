import { useMemo, useState } from 'react'
import { Link } from '@tanstack/react-router'
import { Copy, Eye, EyeOff, FileUp, Pencil, Plus, RotateCcw, Save, ScanSearch, Trash2 } from 'lucide-react'
import { toast } from 'sonner'
import { getLang, t, tk } from '@/i18n'
import {
  api,
  type CueValue,
  type RedactAction,
  type RedactConfig,
  type RedactConfigResponse,
  type RedactCustomType,
  type RedactFormat,
  type RedactGroup,
  type RedactPreview,
  type RedactScope,
  type RedactType,
  type RegexCheck,
} from '@/lib/api'
import { useGet, useInvalidate } from '@/lib/query'
import { cn } from '@/lib/utils'
import { Alert, AlertDescription } from '@/components/ui/alert'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { Checkbox } from '@/components/ui/checkbox'
import { Dialog, DialogContent, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog'
import { Input } from '@/components/ui/input'
import { RadioGroup, RadioGroupItem } from '@/components/ui/radio-group'
import { Skeleton } from '@/components/ui/skeleton'
import { Switch } from '@/components/ui/switch'
import { Tabs, TabsContent, TabsList, TabsTrigger } from '@/components/ui/tabs'
import { Textarea } from '@/components/ui/textarea'
import { ConfirmDialog } from '@/components/confirm-dialog'
import { Field } from '@/components/form-field'
import { CheckRow, SimpleSelect, TagInput } from '@/components/form-controls'
import { PageHeader, SectionTitle } from '@/components/page'
import { Empty, ErrorAlert } from '@/components/query-state'
import { ByValue, Overview } from './records'

const SCOPES: { value: RedactScope; label: string; hint: string }[] = [
  { value: 'off', label: tk('关闭@@off'), hint: tk('所有请求都不脱敏') },
  { value: 'opt_in', label: tk('按 Key 或路由开启'), hint: tk('只遮开了「脱敏」选项的 API Key 或路由上的请求') },
  { value: 'all', label: tk('所有请求'), hint: tk('所有对话请求都脱敏，不看 Key / 路由选项') },
]

const ACTIONS: { value: RedactAction; label: string }[] = [
  { value: 'mask', label: tk('脱敏@@action') },
  { value: 'warn', label: tk('只提醒') },
  { value: 'block', label: tk('拦截') },
]

const GROUPS: { key: RedactGroup; title: string; hint: string }[] = [
  { key: 'secret', title: tk('密钥'), hint: tk('API Key、令牌、私钥、口令、连接串等') },
  { key: 'pii', title: tk('个人信息'), hint: tk('邮箱、手机号、证件号、银行卡、人名、地址等') },
  { key: 'network', title: tk('网络与设备'), hint: tk('IP、主机、用户目录、存储桶、设备序列号等；容易误伤代码与日志，按需开启') },
  { key: 'custom', title: tk('自定义'), hint: tk('脱敏词与自定义类型') },
]

const DETECTORS: Record<RedactType['detector'], string> = {
  rule: tk('规则'),
  cue: tk('提示词'),
  heuristic: tk('启发式'),
  model: tk('本地模型'),
  custom: tk('自定义'),
}

const SOURCES: Record<string, string> = {
  rule: tk('规则'),
  heuristic: tk('启发式'),
  model: tk('本地模型'),
  custom: tk('自定义'),
}

const CUE_VALUES: { value: CueValue; label: string }[] = [
  { value: 'alnum', label: tk('字母数字（至少一个数字）') },
  { value: 'digits', label: tk('数字（可带空格、横线）') },
  { value: 'word', label: tk('一个词') },
  { value: 'until_punct', label: tk('到标点为止') },
  { value: 'regex', label: tk('正则') },
]

const CHECKS: { value: RegexCheck; label: string }[] = [
  { value: 'none', label: tk('不校验') },
  { value: 'luhn', label: tk('Luhn 校验') },
  { value: 'length', label: tk('长度范围') },
]

const WORD = 'WORD'

const errorToast = (e: unknown) => toast.error((e as Error).message)
const lang = () => getLang()
const typeName = (ty: RedactType | undefined, kind: string) => (ty ? ty.name[lang()] : kind)

/** 某类型在草稿设置下的开关与动作（没写的取缺省） */
function typeState(cfg: RedactConfig, ty: RedactType) {
  if (ty.custom) {
    const c = cfg.custom_types.find((x) => x.code === ty.kind)
    return { enabled: c?.enabled ?? false, action: c?.action ?? 'mask', format: c?.format ?? 'placeholder' }
  }
  const o = cfg.types[ty.kind]
  return { enabled: o?.enabled ?? ty.default, action: o?.action ?? 'mask', format: o?.format ?? 'placeholder' }
}

/** 草稿里的全部类型：内置的取接口给的目录，自定义的按草稿重新生成 */
function draftTypes(base: RedactType[], cfg: RedactConfig): RedactType[] {
  const builtin = base.filter((x) => !x.custom)
  const custom: RedactType[] = cfg.custom_types.map((c) => ({
    kind: c.code, group: 'custom', default: true, detector: 'custom', custom: true,
    name: { zh: c.name, en: c.name }, desc: { zh: '', en: '' }, example: '',
    enabled: c.enabled, effective: c.enabled, action: c.action, format: c.format, shape: true,
  }))
  return [...builtin, ...custom]
}

export function Redact() {
  const q = useGet<RedactConfigResponse>('/redact/config')
  const invalidate = useInvalidate()
  // 草稿：没改过时就是服务端的设置（edited 为 null）
  const [edited, setDraft] = useState<RedactConfig | null>(null)
  const [saving, setSaving] = useState(false)
  const draft = edited ?? q.data?.config ?? null

  const dirty = !!q.data && !!draft && JSON.stringify(q.data.config) !== JSON.stringify(draft)
  const types = useMemo(() => (q.data && draft ? draftTypes(q.data.types, draft) : []), [q.data, draft])

  const save = async () => {
    if (!draft) return
    setSaving(true)
    try {
      await api.put<RedactConfigResponse>('/redact/config', draft)
      await invalidate('/redact')
      setDraft(null)
      toast.success(t('已保存'))
    } catch (e) {
      errorToast(e)
    } finally {
      setSaving(false)
    }
  }

  return (
    <>
      <PageHeader title={t('脱敏')} subtitle={t('发往上游前把敏感内容换成占位符，回复里再换回原值；客户端无感知')}
        actions={draft && (
          <>
            {dirty && <span className='text-xs text-muted-foreground'>{t('有未保存的修改')}</span>}
            <Button variant='outline' disabled={!dirty || saving} onClick={() => setDraft(null)}><RotateCcw /> {t('撤销修改')}</Button>
            <Button disabled={!dirty || saving} onClick={save}><Save /> {t('保存')}</Button>
          </>
        )} />
      {q.error && <ErrorAlert message={q.error.message} />}
      {!draft && !q.error && <Skeleton className='h-96 rounded-xl' />}
      {q.data && draft && (
        <>
          {q.data.source === 'legacy' && (
            <Alert className='mb-4'>
              <AlertDescription>{t('当前设置由旧的运行参数（redact_pii、redact_rules、redact_ner…）推导而来；在本页保存一次后改以本页为准，旧参数不再生效。')}</AlertDescription>
            </Alert>
          )}
          <Tabs defaultValue='overview'>
            <TabsList className='mb-4'>
              <TabsTrigger value='overview'>{t('总览')}</TabsTrigger>
              <TabsTrigger value='rules'>{t('要遮什么')}</TabsTrigger>
              <TabsTrigger value='custom'>{t('自定义类型')}</TabsTrigger>
              <TabsTrigger value='values'>{t('按值')}</TabsTrigger>
              <TabsTrigger value='try'>{t('试一试')}</TabsTrigger>
            </TabsList>
            <TabsContent value='overview'>
              <Overview types={types} />
            </TabsContent>
            <TabsContent value='values'>
              <ByValue types={types} record={q.data.config.record} />
            </TabsContent>
            <TabsContent value='rules'>
              <Rules cfg={draft} setCfg={setDraft} types={types} slm={q.data.slm_enabled} />
            </TabsContent>
            <TabsContent value='custom'>
              <CustomTypes cfg={draft} setCfg={setDraft} max={q.data.max_custom_types} />
            </TabsContent>
            <TabsContent value='try'>
              <TryIt cfg={draft} types={types} slm={q.data.slm_enabled} />
            </TabsContent>
          </Tabs>
        </>
      )}
    </>
  )
}

type CfgProps = { cfg: RedactConfig; setCfg: (c: RedactConfig) => void }

// ─────────────────────────── 要遮什么 ───────────────────────────

function Rules({ cfg, setCfg, types, slm }: CfgProps & { types: RedactType[]; slm: boolean }) {
  const [shapeHelp, setShapeHelp] = useState(false)
  const setType = (ty: RedactType, patch: Partial<{ enabled: boolean; action: RedactAction; format: RedactFormat }>) => {
    if (ty.custom) {
      setCfg({ ...cfg, custom_types: cfg.custom_types.map((c) => (c.code === ty.kind ? { ...c, ...patch } : c)) })
    } else {
      setCfg({ ...cfg, types: { ...cfg.types, [ty.kind]: { ...typeState(cfg, ty), ...patch } } })
    }
  }
  return (
    <div className='grid gap-6'>
      <section className='rounded-xl border bg-card px-5 py-4'>
        <h2 className='mb-2 text-sm font-semibold'>{t('范围')}</h2>
        <RadioGroup value={cfg.scope} onValueChange={(v) => setCfg({ ...cfg, scope: v as RedactScope })} aria-label={t('范围')}
          className='grid gap-2 sm:grid-cols-3'>
          {SCOPES.map((s) => (
            <label key={s.value} className={cn('flex cursor-pointer items-start gap-2.5 rounded-lg border p-3', cfg.scope === s.value && 'border-primary bg-primary-soft')}>
              <RadioGroupItem value={s.value} className='mt-0.5' />
              <span className='text-sm'>
                <span className='font-medium'>{t(s.label)}</span>
                <span className='block text-xs text-muted-foreground'>{t(s.hint)}</span>
              </span>
            </label>
          ))}
        </RadioGroup>
        <div className='mt-3 border-t pt-3'>
          <CheckRow checked={cfg.record} onChange={(v) => setCfg({ ...cfg, record: v })} label={t('脱敏记录（按值）')}
            hint={t('记下每个被遮的值：类型、开头、长度、次数与最近一次的 Key / 上游，不存原值（只存摘要）；关掉后只有按类型的计数。')} />
        </div>
      </section>

      {GROUPS.map((g) => {
        const on = cfg.groups[g.key]
        const list = types.filter((x) => x.group === g.key)
        return (
          <section key={g.key}>
            <div className='mb-2 flex items-center gap-3'>
              <h2 className='text-sm font-semibold text-subtle-foreground'>{t(g.title)}</h2>
              <Switch checked={on} onCheckedChange={(v) => setCfg({ ...cfg, groups: { ...cfg.groups, [g.key]: v } })} aria-label={t(g.title)} />
              <span className='text-xs text-muted-foreground'>{t(g.hint)}</span>
            </div>
            <div className={cn('overflow-hidden rounded-xl border bg-card', !on && 'opacity-60')}>
              {list.map((ty, i) => {
                const st = typeState(cfg, ty)
                return (
                  <div key={ty.kind} className={cn('flex flex-wrap items-center gap-x-6 gap-y-2 px-5 py-3', i > 0 && 'border-t')}>
                    <div className='min-w-0 flex-1 basis-80'>
                      <div className='flex flex-wrap items-center gap-2'>
                        <span className='font-medium'>{typeName(ty, ty.kind)}</span>
                        <code className='text-xs text-muted-foreground'>{ty.kind}</code>
                        <Badge variant='muted'>{t(DETECTORS[ty.detector])}</Badge>
                      </div>
                      {ty.desc[lang()] && <p className='mt-0.5 text-xs text-muted-foreground'>{ty.desc[lang()]}</p>}
                      {ty.example && <p className='truncate font-mono text-xs text-muted-foreground'>{t('例')} {ty.example}</p>}
                    </div>
                    <div className='flex items-center gap-3'>
                      <Switch checked={st.enabled} disabled={!on} onCheckedChange={(v) => setType(ty, { enabled: v })} aria-label={t('启用')} />
                      <SimpleSelect className='w-28' value={st.action} disabled={!on || !st.enabled}
                        options={ACTIONS.map((a) => ({ value: a.value, label: t(a.label) }))}
                        onChange={(v) => setType(ty, { action: v as RedactAction })} />
                      {ty.shape && st.enabled && st.action === 'mask' && (
                        <Switch checked={st.format === 'shape'} onCheckedChange={(v) => {
                          setType(ty, { format: v ? 'shape' : 'placeholder' })
                          if (v && localStorage.getItem('litegate-shape-help') !== '1') setShapeHelp(true)
                        }} aria-label={t('保留格式')} />
                      )}
                    </div>
                  </div>
                )
              })}
              {list.length === 0 && <Empty>{t('没有类型')}</Empty>}
            </div>
          </section>
        )
      })}

      <ModelCard cfg={cfg} setCfg={setCfg} slm={slm} />
      <WordsCard cfg={cfg} setCfg={setCfg} types={types} />
      <section>
        <SectionTitle className='mt-0'>{t('从不脱敏')}</SectionTitle>
        <div className='rounded-xl border bg-card px-5 py-4'>
          <p className='mb-2 text-xs text-muted-foreground'>
            {t('这些值即使被认出也原样发出（整串匹配，可用 * 通配，如 build-*-public）。API Key 形状的值与自定义类型的命中不受影响。')}
          </p>
          <TagInput mono value={cfg.never} onChange={(v) => setCfg({ ...cfg, never: v })} placeholder={t('输入后回车')} />
        </div>
      </section>
      <Dialog open={shapeHelp} onOpenChange={(o) => {
        if (!o) {
          localStorage.setItem('litegate-shape-help', '1')
          setShapeHelp(false)
        }
      }}>
        <DialogContent className='sm:max-w-lg'>
          <DialogHeader><DialogTitle>{t('保留格式')}</DialogTitle></DialogHeader>
          <p className='text-sm text-muted-foreground'>
            {t('替身不是真值，但看起来像：长度、前缀和字符类别都与原值一致，适合代码与配置场景。同一 API Key 下同一个值会得到同一个替身；不同 Key 的替身不同。')}
          </p>
          <DialogFooter><Button onClick={() => {
            localStorage.setItem('litegate-shape-help', '1')
            setShapeHelp(false)
          }}>{t('知道了')}</Button></DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  )
}

function ModelCard({ cfg, setCfg, slm }: CfgProps & { slm: boolean }) {
  const m = cfg.model
  const set = (patch: Partial<RedactConfig['model']>) => setCfg({ ...cfg, model: { ...m, ...patch } })
  return (
    <section>
      <SectionTitle className='mt-0'>{t('本地小模型识别')}</SectionTitle>
      <div className={cn('grid gap-4 rounded-xl border bg-card px-5 py-4', !slm && 'opacity-60')}>
        {!slm && (
          <p className='text-xs text-muted-foreground'>
            {t('本地小模型没有开启（运行参数 slm_enabled）；开启后可用它从用户消息里识别人名与具体地址。')}{' '}
            <Link to='/settings' className='text-primary underline-offset-4 hover:underline'>{t('去运行参数')}</Link>
          </p>
        )}
        <CheckRow checked={m.enabled} disabled={!slm} onChange={(v) => set({ enabled: v })} label={t('用本地小模型识别人名 / 地址')}
          hint={t('只读用户自己写的消息；认出的值在整个请求里（含历史、系统提示、工具结果）都换成占位符。人名、地址两类关着时不调用。')} />
        <div className='grid gap-4 sm:grid-cols-2'>
          <Field label={t('最多等多久（毫秒）')} hint={t('到点还没读完时按下面的方式处理，没读完的在后台继续读')}>
            <Input type='number' min={100} max={60000} disabled={!slm || !m.enabled} value={m.timeout_ms}
              onChange={(e) => set({ timeout_ms: Number(e.target.value) || 0 })} />
          </Field>
          <Field label={t('超时或出错时')}>
            <SimpleSelect value={m.on_fail} disabled={!slm || !m.enabled} onChange={(v) => set({ on_fail: v as 'rules' | 'block' })}
              options={[{ value: 'rules', label: t('按规则继续') }, { value: 'block', label: t('拦下请求（503，客户端可重试）') }]} />
          </Field>
        </div>
      </div>
    </section>
  )
}

function WordsCard({ cfg, setCfg, types }: CfgProps & { types: RedactType[] }) {
  const [text, setText] = useState('')
  const [type, setType] = useState(WORD)
  const [show, setShow] = useState(false)
  const [importing, setImporting] = useState(false)
  const typeOptions = types.map((x) => ({ value: x.kind, label: typeName(x, x.kind) }))
  const byKind = new Map(types.map((x) => [x.kind, x]))

  const add = (texts: string[], ty: string) => {
    const have = new Set(cfg.words.map((w) => `${w.type}\u0000${w.text}`))
    const fresh = [...new Set(texts.map((s) => s.trim()).filter(Boolean))].filter((s) => !have.has(`${ty}\u0000${s}`))
    if (fresh.length) setCfg({ ...cfg, words: [...cfg.words, ...fresh.map((s) => ({ text: s, type: ty, ignore_case: false, whole_word: false }))] })
    return fresh.length
  }
  const hide = (s: string) => (show ? s : `${[...s][0] ?? ''}${'•'.repeat(Math.min(6, Math.max(1, [...s].length - 1)))}`)
  const update = (i: number, patch: Partial<RedactConfig['words'][number]>) =>
    setCfg({ ...cfg, words: cfg.words.map((w, j) => (j === i ? { ...w, ...patch } : w)) })

  const copy = async () => {
    try {
      await navigator.clipboard.writeText(cfg.words.map((w) => w.text).join('\n'))
      toast.success(t('已复制'))
    } catch (e) {
      errorToast(e)
    }
  }

  return (
    <section>
      <SectionTitle className='mt-0' actions={
        <div className='flex items-center gap-1'>
          <Button variant='ghost' size='sm' onClick={() => setShow(!show)}>{show ? <EyeOff /> : <Eye />} {show ? t('隐藏') : t('显示')}</Button>
          <Button variant='ghost' size='sm' onClick={() => setImporting(true)}><FileUp /> {t('导入')}</Button>
          <Button variant='ghost' size='sm' disabled={!cfg.words.length} onClick={copy}><Copy /> {t('复制')}</Button>
        </div>
      }>{t('脱敏词')}</SectionTitle>
      <div className='overflow-hidden rounded-xl border bg-card'>
        <form className='flex flex-wrap items-center gap-2 px-5 py-3' onSubmit={(e) => {
          e.preventDefault()
          if (add([text], type)) setText('')
        }}>
          <Input className='min-w-48 flex-1' value={text} onChange={(e) => setText(e.target.value)} placeholder={t('要遮的词，如项目代号、客户名')} />
          <SimpleSelect className='w-44' value={type} onChange={setType} options={typeOptions} />
          <Button type='submit' disabled={!text.trim()}><Plus /> {t('添加')}</Button>
        </form>
        {cfg.words.map((w, i) => (
          <div key={`${w.type}:${w.text}`} className='flex flex-wrap items-center gap-x-5 gap-y-2 border-t px-5 py-2'>
            <span className='min-w-0 flex-1 basis-40 truncate font-mono text-sm'>{hide(w.text)}</span>
            <Badge variant='muted'>{typeName(byKind.get(w.type), w.type)}</Badge>
            <label className='flex items-center gap-1.5 text-xs'>
              <Checkbox checked={w.ignore_case} onCheckedChange={(v) => update(i, { ignore_case: v === true })} /> {t('不分大小写')}
            </label>
            <label className='flex items-center gap-1.5 text-xs'>
              <Checkbox checked={w.whole_word} onCheckedChange={(v) => update(i, { whole_word: v === true })} /> {t('整词')}
            </label>
            <Button variant='ghost' size='icon' aria-label={t('删除')} onClick={() => setCfg({ ...cfg, words: cfg.words.filter((_, j) => j !== i) })}><Trash2 /></Button>
          </div>
        ))}
        {cfg.words.length === 0 && <div className='border-t'><Empty>{t('还没有脱敏词。没指定类型的词归「自定义词」，占位符形如 [[LG_WORD_1]]。')}</Empty></div>}
      </div>
      {importing && <ImportDialog types={typeOptions} onClose={() => setImporting(false)} onImport={(lines, ty) => {
        const n = add(lines, ty)
        toast.success(t('已导入 {n} 个词', { n }))
        setImporting(false)
      }} />}
    </section>
  )
}

function ImportDialog({ types, onClose, onImport }: {
  types: { value: string; label: string }[]
  onClose: () => void
  onImport: (lines: string[], type: string) => void
}) {
  const [text, setText] = useState('')
  const [type, setType] = useState(WORD)
  // 每行一个；也认 CSV 的第一列
  const lines = text.split('\n').map((l) => l.split(',')[0].trim()).filter(Boolean)
  return (
    <Dialog open onOpenChange={(o) => !o && onClose()}>
      <DialogContent className='sm:max-w-lg'>
        <DialogHeader><DialogTitle>{t('导入脱敏词')}</DialogTitle></DialogHeader>
        <div className='grid gap-4'>
          <Field label={t('每行一个词（CSV 取第一列）')}>
            <Textarea rows={8} value={text} onChange={(e) => setText(e.target.value)} className='font-mono text-[13px]' />
          </Field>
          <Field label={t('类型')}><SimpleSelect value={type} onChange={setType} options={types} /></Field>
        </div>
        <DialogFooter>
          <Button variant='outline' onClick={onClose}>{t('取消')}</Button>
          <Button disabled={!lines.length} onClick={() => onImport(lines, type)}>{t('导入 {n} 个', { n: lines.length })}</Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}

// ─────────────────────────── 自定义类型 ───────────────────────────

function methods(c: RedactCustomType) {
  const out: string[] = []
  if (c.regex.length) out.push(t('正则 ×{n}', { n: c.regex.length }))
  if (c.cues) out.push(t('提示词：{words}', { words: c.cues.words.join(t('、')) }))
  if (c.words.length) out.push(t('词表 ×{n}', { n: c.words.length }))
  return out.join(' · ')
}

function CustomTypes({ cfg, setCfg, max }: CfgProps & { max: number }) {
  const [editing, setEditing] = useState<{ index: number | null } | null>(null)
  const [deleting, setDeleting] = useState<number | null>(null)
  const list = cfg.custom_types
  const patch = (i: number, p: Partial<RedactCustomType>) => setCfg({ ...cfg, custom_types: list.map((c, j) => (j === i ? { ...c, ...p } : c)) })

  return (
    <>
      <div className='mb-3 flex flex-wrap items-center gap-3'>
        <Button disabled={list.length >= max} onClick={() => setEditing({ index: null })}><Plus /> {t('新建类型')}</Button>
        <span className='text-xs text-muted-foreground'>{t('用正则、提示词或词表定义自己的敏感信息类型（任一命中即算），占位符形如 [[LG_代码_1]]。最多 {max} 个。', { max })}</span>
      </div>
      <div className={cn('overflow-hidden rounded-xl border bg-card', !cfg.groups.custom && 'opacity-60')}>
        {list.map((c, i) => (
          <div key={c.code} className={cn('flex flex-wrap items-center gap-x-6 gap-y-2 px-5 py-3', i > 0 && 'border-t')}>
            <div className='min-w-0 flex-1 basis-80'>
              <div className='flex items-center gap-2'>
                <span className='font-medium'>{c.name}</span>
                <code className='text-xs text-muted-foreground'>{c.code}</code>
              </div>
              <p className='truncate text-xs text-muted-foreground'>{methods(c)}</p>
            </div>
            <div className='flex items-center gap-1'>
              <Switch checked={c.enabled} onCheckedChange={(v) => patch(i, { enabled: v })} aria-label={t('启用')} />
              <SimpleSelect className='ms-2 w-28' value={c.action} disabled={!c.enabled}
                options={ACTIONS.map((a) => ({ value: a.value, label: t(a.label) }))} onChange={(v) => patch(i, { action: v as RedactAction })} />
              <Button variant='ghost' size='icon' className='ms-2' aria-label={t('编辑')} onClick={() => setEditing({ index: i })}><Pencil /></Button>
              <Button variant='ghost' size='icon' aria-label={t('删除')} onClick={() => setDeleting(i)}><Trash2 /></Button>
            </div>
          </div>
        ))}
        {list.length === 0 && <Empty>{t('还没有自定义类型。例如「工号」：提示词「工号、员工编号」+ 字母数字 4–12 位，就能把「我的工号：A10293」里的 A10293 遮掉。')}</Empty>}
      </div>
      {editing && (
        <CustomTypeDialog cfg={cfg} index={editing.index} onClose={() => setEditing(null)}
          onSave={(c) => {
            const next = editing.index === null ? [...list, c] : list.map((x, j) => (j === editing.index ? c : x))
            // 别处（脱敏词、逐类覆盖）引用了改名前的代码：一起改
            const old = editing.index === null ? null : list[editing.index].code
            const rename = (k: string) => (old && k === old ? c.code : k)
            setCfg({
              ...cfg,
              custom_types: next,
              words: cfg.words.map((w) => ({ ...w, type: rename(w.type) })),
              types: Object.fromEntries(Object.entries(cfg.types).filter(([k]) => k !== old)),
            })
            setEditing(null)
          }} />
      )}
      <ConfirmDialog open={deleting !== null} onOpenChange={(o) => !o && setDeleting(null)} title={t('删除类型')} destructive confirmText={t('删除')}
        desc={t('确定删除「{name}」？归到这个类型的脱敏词会改归「自定义词」。保存后生效。', { name: deleting === null ? '' : list[deleting]?.name ?? '' })}
        handleConfirm={() => {
          if (deleting === null) return
          const code = list[deleting].code
          setCfg({
            ...cfg,
            custom_types: list.filter((_, j) => j !== deleting),
            words: cfg.words.map((w) => (w.type === code ? { ...w, type: WORD } : w)),
            types: Object.fromEntries(Object.entries(cfg.types).filter(([k]) => k !== code)),
          })
          setDeleting(null)
        }} />
    </>
  )
}

const blankType = (): RedactCustomType => ({
  code: '', name: '', enabled: true, action: 'mask', format: 'placeholder', regex: [], cues: null, words: [], samples: [],
})

function CustomTypeDialog({ cfg, index, onClose, onSave }: {
  cfg: RedactConfig
  index: number | null
  onClose: () => void
  onSave: (c: RedactCustomType) => void
}) {
  const [c, setC] = useState<RedactCustomType>(() => (index === null ? blankType() : structuredClone(cfg.custom_types[index])))
  const [samples, setSamples] = useState(c.samples.join('\n'))
  const [ignoreCase, setIgnoreCase] = useState(c.words[0]?.ignore_case ?? false)
  const [wholeWord, setWholeWord] = useState(c.words[0]?.whole_word ?? false)
  const [error, setError] = useState<string | null>(null)
  const [checking, setChecking] = useState(false)
  const [sample, setSample] = useState(c.samples[0] ?? '')
  const [preview, setPreview] = useState<RedactPreview | null>(null)

  const build = (): RedactCustomType => ({
    ...c,
    code: c.code.trim().toUpperCase(),
    name: c.name.trim() || c.code.trim().toUpperCase(),
    words: c.words.map((w) => ({ ...w, ignore_case: ignoreCase, whole_word: wholeWord })),
    samples: samples.split('\n').map((s) => s.trim()).filter(Boolean),
  })
  /** 只留这一个类型、其余都关的设置：预览与校验用 */
  const isolated = (ct: RedactCustomType): RedactConfig => ({
    ...cfg,
    groups: { secret: false, pii: false, network: false, custom: true },
    words: [],
    custom_types: [...cfg.custom_types.filter((_, j) => j !== index).map((x) => ({ ...x, enabled: false })), { ...ct, enabled: true, action: 'mask' }],
    types: {},
  })

  const check = async (text: string) => {
    const ct = build()
    setChecking(true)
    try {
      const r = await api.post<RedactPreview>('/redact/preview', { text, config: isolated(ct) })
      setError(null)
      return { ct, r }
    } catch (e) {
      setError((e as Error).message)
      return null
    } finally {
      setChecking(false)
    }
  }

  const runPreview = async () => {
    const res = await check(sample)
    setPreview(res ? res.r : null)
  }
  const submit = async () => {
    const res = await check('')
    if (res) onSave(res.ct)
  }

  const setRegex = (i: number, p: Partial<RedactCustomType['regex'][number]>) =>
    setC({ ...c, regex: c.regex.map((r, j) => (j === i ? { ...r, ...p } : r)) })

  return (
    <Dialog open onOpenChange={(o) => !o && onClose()}>
      <DialogContent className='max-h-[90vh] overflow-y-auto sm:max-w-4xl'>
        <DialogHeader><DialogTitle>{index === null ? t('新建类型') : t('编辑类型')}</DialogTitle></DialogHeader>
        <div className='grid gap-6 lg:grid-cols-[1fr_20rem]'>
          <div className='grid content-start gap-5'>
            <div className='grid gap-4 sm:grid-cols-2'>
              <Field label={t('显示名')} required><Input value={c.name} onChange={(e) => setC({ ...c, name: e.target.value })} placeholder={t('工号')} /></Field>
              <Field label={t('代码')} required hint={t('大写字母开头，大写字母 / 数字 / 下划线，2–16 字；占位符 [[LG_代码_N]]')}>
                <Input className='font-mono' value={c.code} onChange={(e) => setC({ ...c, code: e.target.value.toUpperCase() })} placeholder='EMPLOYEE_ID' />
              </Field>
            </div>

            <div className='rounded-lg border p-3'>
              <div className='flex items-center justify-between gap-4'>
                <div>
                  <h3 className='text-sm font-semibold'>{t('保留格式')}</h3>
                  <p className='mt-1 text-xs text-muted-foreground'>{t('替身可能恰好是一个真实的值。')}</p>
                </div>
                <Switch checked={c.format === 'shape'} disabled={c.action !== 'mask'}
                  onCheckedChange={(v) => setC({ ...c, format: v ? 'shape' : 'placeholder' })} aria-label={t('保留格式')} />
              </div>
            </div>

            <section className='grid gap-2'>
              <div className='flex items-center justify-between'>
                <h3 className='text-sm font-semibold'>{t('正则')}</h3>
                <Button variant='ghost' size='sm' disabled={c.regex.length >= 8}
                  onClick={() => setC({ ...c, regex: [...c.regex, { pattern: '', group: 0, check: 'none', min: 1, max: 500 }] })}><Plus /> {t('添加')}</Button>
              </div>
              {c.regex.map((r, i) => (
                <div key={i} className='grid gap-2 rounded-lg border p-3'>
                  <div className='flex items-center gap-2'>
                    <Input className='flex-1 font-mono' value={r.pattern} onChange={(e) => setRegex(i, { pattern: e.target.value })} placeholder='HT-\d{4}-\d{3,6}' />
                    <Button variant='ghost' size='icon' aria-label={t('删除')} onClick={() => setC({ ...c, regex: c.regex.filter((_, j) => j !== i) })}><Trash2 /></Button>
                  </div>
                  <div className='flex flex-wrap items-center gap-3 text-xs'>
                    <label className='flex items-center gap-1.5'>{t('取第几组')}
                      <Input type='number' min={0} max={99} className='h-8 w-16' value={r.group} onChange={(e) => setRegex(i, { group: Number(e.target.value) || 0 })} />
                    </label>
                    <SimpleSelect className='h-8 w-32' value={r.check} onChange={(v) => setRegex(i, { check: v as RegexCheck })}
                      options={CHECKS.map((o) => ({ value: o.value, label: t(o.label) }))} />
                    {r.check === 'length' && (
                      <label className='flex items-center gap-1.5'>
                        <Input type='number' min={1} className='h-8 w-16' value={r.min} onChange={(e) => setRegex(i, { min: Number(e.target.value) || 1 })} />–
                        <Input type='number' min={1} className='h-8 w-16' value={r.max} onChange={(e) => setRegex(i, { max: Number(e.target.value) || 1 })} />{t('字')}
                      </label>
                    )}
                  </div>
                </div>
              ))}
            </section>

            <section className='grid gap-2'>
              <CheckRow checked={c.cues !== null} label={<span className='font-semibold'>{t('提示词')}</span>}
                hint={t('认「提示词 + 可选的：/:/=/是/为 + 值」，只遮值，如「工号：A10293」遮 A10293')}
                onChange={(v) => setC({ ...c, cues: v ? { words: [], value: 'alnum', min: 2, max: 64, pattern: null } : null })} />
              {c.cues && (
                <div className='grid gap-3 rounded-lg border p-3'>
                  <TagInput value={c.cues.words} onChange={(v) => setC({ ...c, cues: { ...c.cues!, words: v } })} placeholder={t('提示词，回车添加')} />
                  <div className='flex flex-wrap items-center gap-3 text-xs'>
                    <SimpleSelect className='h-8 w-56' value={c.cues.value} onChange={(v) => setC({ ...c, cues: { ...c.cues!, value: v as CueValue } })}
                      options={CUE_VALUES.map((o) => ({ value: o.value, label: t(o.label) }))} />
                    <label className='flex items-center gap-1.5'>
                      <Input type='number' min={1} className='h-8 w-16' value={c.cues.min} onChange={(e) => setC({ ...c, cues: { ...c.cues!, min: Number(e.target.value) || 1 } })} />–
                      <Input type='number' min={1} className='h-8 w-16' value={c.cues.max} onChange={(e) => setC({ ...c, cues: { ...c.cues!, max: Number(e.target.value) || 1 } })} />{t('字')}
                    </label>
                  </div>
                  {c.cues.value === 'regex' && (
                    <Input className='font-mono' value={c.cues.pattern ?? ''} placeholder='HT-\d{4}-\d{3}'
                      onChange={(e) => setC({ ...c, cues: { ...c.cues!, pattern: e.target.value } })} />
                  )}
                </div>
              )}
            </section>

            <section className='grid gap-2'>
              <h3 className='text-sm font-semibold'>{t('词表')}</h3>
              <TagInput value={c.words.map((w) => w.text)} placeholder={t('固定的词，回车添加')}
                onChange={(v) => setC({ ...c, words: v.map((text) => ({ text, ignore_case: ignoreCase, whole_word: wholeWord })) })} />
              <div className='flex gap-5'>
                <CheckRow checked={ignoreCase} onChange={setIgnoreCase} label={t('不分大小写')} />
                <CheckRow checked={wholeWord} onChange={setWholeWord} label={t('整词')} />
              </div>
            </section>

            <Field label={t('样例（每行一条，保存时每条都必须被认出）')}>
              <Textarea rows={3} value={samples} onChange={(e) => setSamples(e.target.value)} placeholder={t('我的工号：A10293')} />
            </Field>
          </div>

          <aside className='grid content-start gap-2 rounded-lg bg-secondary/50 p-3'>
            <h3 className='text-sm font-semibold'>{t('预览')}</h3>
            <Textarea rows={5} value={sample} onChange={(e) => setSample(e.target.value)} placeholder={t('贴一段样例文字')} className='bg-background' />
            <Button variant='outline' size='sm' disabled={!sample.trim() || checking} onClick={runPreview}><ScanSearch /> {t('识别')}</Button>
            {preview && <Highlighted segments={preview.segments} types={[]} />}
            {preview && <pre className='whitespace-pre-wrap break-all rounded-md bg-background p-2 font-mono text-xs'>{preview.masked}</pre>}
          </aside>
        </div>
        {error && <ErrorAlert message={error} />}
        <DialogFooter>
          <Button variant='outline' onClick={onClose}>{t('取消')}</Button>
          <Button disabled={!c.code.trim() || checking} onClick={submit}>{t('确定')}</Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}

// ─────────────────────────── 试一试 ───────────────────────────

const ACTION_STYLE: Record<RedactAction, string> = {
  mask: 'bg-primary-soft text-primary',
  warn: 'bg-warning-soft text-warning',
  block: 'bg-destructive-soft text-destructive',
}

function Highlighted({ segments, types }: { segments: RedactPreview['segments']; types: RedactType[] }) {
  const byKind = new Map(types.map((x) => [x.kind, x]))
  return (
    <div className='whitespace-pre-wrap break-all rounded-md border bg-background p-3 text-sm leading-relaxed'>
      {segments.map((s, i) => s.kind ? (
        <mark key={i} className={cn('rounded px-0.5', ACTION_STYLE[s.action ?? 'mask'])}
          title={`${typeName(byKind.get(s.kind), s.kind)} · ${t(SOURCES[s.source ?? 'rule'])} · ${t(ACTIONS.find((a) => a.value === s.action)?.label ?? '')}`}>
          {s.text}
        </mark>
      ) : <span key={i}>{s.text}</span>)}
    </div>
  )
}

/** 发往上游的样子：保留格式的替身没有占位符括号，用虚线下划线标出 */
function MaskedPreview({ segments }: { segments: RedactPreview['segments'] }) {
  return (
    <div className='whitespace-pre-wrap break-all rounded-md border bg-card p-3 font-mono text-xs'>
      {segments.map((s, i) => {
        const text = s.format === 'shape' && s.placeholder ? s.placeholder : s.text
        return s.format === 'shape'
          ? <span key={i} className='underline decoration-dashed decoration-from-font underline-offset-4' title={t('保留格式的替身')}>{text}</span>
          : <span key={i}>{text}</span>
      })}
    </div>
  )
}

const MODEL_STATUS: Record<RedactPreview['model'], string> = {
  off: tk('未参与'),
  used: tk('已参与'),
  timeout: tk('超时，只按规则'),
  error: tk('出错，只按规则'),
}

function TryIt({ cfg, types, slm }: { cfg: RedactConfig; types: RedactType[]; slm: boolean }) {
  const [text, setText] = useState('')
  const [model, setModel] = useState(false)
  const [busy, setBusy] = useState(false)
  const [res, setRes] = useState<RedactPreview | null>(null)
  const byKind = new Map(types.map((x) => [x.kind, x]))

  const run = async () => {
    setBusy(true)
    try {
      setRes(await api.post<RedactPreview>('/redact/preview', { text, config: cfg, model }))
    } catch (e) {
      errorToast(e)
    } finally {
      setBusy(false)
    }
  }

  const counts = (m: Record<string, number>) => Object.entries(m).sort((a, b) => b[1] - a[1])

  return (
    <div className='grid gap-4'>
      <p className='text-sm text-muted-foreground'>{t('按当前设置（含未保存的修改）识别一段文字；不存任何东西，也不计入统计。')}</p>
      <Textarea rows={8} value={text} onChange={(e) => setText(e.target.value)}
        placeholder={t('贴一段文字或一段 JSON 请求体，例如：请联系王建国 13812345678，key sk-live0123456789abcdefghijkl')} />
      <div className='flex flex-wrap items-center gap-4'>
        <Button disabled={!text.trim() || busy} onClick={run}><ScanSearch /> {t('识别')}</Button>
        <CheckRow checked={model} disabled={!slm || !cfg.model.enabled} onChange={setModel} label={t('本地小模型也参与')}
          hint={!slm ? t('本地小模型没有开启') : undefined} />
      </div>
      {res && (
        <>
          <div className='flex flex-wrap items-center gap-2 text-xs'>
            {counts(res.stats.types).map(([k, n]) => <Badge key={k} variant='info'>{typeName(byKind.get(k), k)} ×{n}</Badge>)}
            {counts(res.stats.warned).map(([k, n]) => <Badge key={k} variant='warning'>{t('只提醒')} {typeName(byKind.get(k), k)} ×{n}</Badge>)}
            {counts(res.stats.blocked).length > 0 && <Badge variant='danger'>{t('会被拦截（400）')}</Badge>}
            {Object.keys(res.stats.types).length === 0 && Object.keys(res.stats.warned).length === 0 && <span className='text-muted-foreground'>{t('没有命中')}</span>}
            <span className='ms-auto text-muted-foreground'>{t('本地小模型：{s}', { s: t(MODEL_STATUS[res.model]) })}</span>
          </div>
          <SectionTitle className='mt-2'>{t('命中')}</SectionTitle>
          <Highlighted segments={res.segments} types={types} />
          <div className='grid gap-4 lg:grid-cols-2'>
            <div>
              <SectionTitle className='mt-2'>{t('发往上游的样子')}</SectionTitle>
              <MaskedPreview segments={res.segments} />
            </div>
            <div>
              <SectionTitle className='mt-2'>{t('还原回来')}</SectionTitle>
              <pre className='whitespace-pre-wrap break-all rounded-md border bg-card p-3 font-mono text-xs'>{res.restored}</pre>
            </div>
          </div>
        </>
      )}
    </div>
  )
}
