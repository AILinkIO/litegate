// 脱敏中心 P2：「总览」（时间段统计、按天、来源 / 去向榜单、按请求列表）与「按值」（designs/D08 §6、§7）
import { useCallback, useMemo, useState } from 'react'
import { useInfiniteQuery } from '@tanstack/react-query'
import { ArrowRight, RefreshCw } from 'lucide-react'
import { getLang, t, tk } from '@/i18n'
import { api, qs, type RedactFlowLink, type RedactFlows, type RedactGroup, type RedactRank, type RedactRequest, type RedactSummary, type RedactType, type RedactValue } from '@/lib/api'
import { axes, baseOption, type ChartTheme } from '@/lib/chart'
import { fmtInt, fmtTime } from '@/lib/format'
import { useNames } from '@/lib/names'
import { useGet } from '@/lib/query'
import { cn } from '@/lib/utils'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Skeleton } from '@/components/ui/skeleton'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from '@/components/ui/table'
import { EChart } from '@/components/charts/echart'
import { SimpleSelect } from '@/components/form-controls'
import { SectionTitle } from '@/components/page'
import { Empty, ErrorAlert } from '@/components/query-state'
import { Segmented } from '@/components/segmented'
import { Stat, StatRow } from '@/components/stat-card'
import { LogSheet } from '@/features/request-logs/log-sheet'

const DAY = 86400e3

const PERIODS = [
  { value: 'today', label: tk('今天') },
  { value: '7d', label: tk('7 天') },
  { value: '30d', label: tk('30 天') },
] as const
type Period = (typeof PERIODS)[number]['value']

type RedactFilters = { keyId: string; cred: string; upstream: string }

/** 时间段起点：今天从本地零点算；按分钟取整，免得每次渲染换缓存键 */
function periodFrom(p: Period) {
  const now = Math.floor(Date.now() / 60000) * 60000
  if (p === 'today') {
    const d = new Date(now)
    d.setHours(0, 0, 0, 0)
    return d.getTime()
  }
  return now - (p === '7d' ? 7 : 30) * DAY
}

const FILTERS: { value: 'all' | RedactGroup | 'model'; label: string }[] = [
  { value: 'all', label: tk('全部') },
  { value: 'secret', label: tk('密钥') },
  { value: 'pii', label: tk('个人信息') },
  { value: 'network', label: tk('网络与设备') },
  { value: 'custom', label: tk('自定义') },
  { value: 'model', label: tk('本地模型') },
]

const SOURCE_LABEL: Record<string, string> = {
  rule: tk('规则'),
  heuristic: tk('启发式'),
  model: tk('本地模型'),
  custom: tk('自定义'),
}

const sorted = (m: Record<string, number>) => Object.entries(m).sort((a, b) => b[1] - a[1])

/** 类型代码 → 显示名（界面语言） */
function useTypeName(types: RedactType[]) {
  return useMemo(() => {
    const m = new Map(types.map((x) => [x.kind, x.name[getLang()]]))
    return (k: string) => m.get(k) ?? k
  }, [types])
}

/** 「邮箱 ×21」这样的计数标签，超过 max 个时显示 +N */
function TypeChips({ counts, warned, name, max = 3 }: {
  counts: Record<string, number>
  warned?: Record<string, number>
  name: (k: string) => string
  max?: number
}) {
  const all = [...sorted(counts).map(([k, n]) => ({ k, n, warn: false })), ...sorted(warned ?? {}).map(([k, n]) => ({ k, n, warn: true }))]
  const shown = all.slice(0, max)
  return (
    <span className='inline-flex flex-wrap items-center gap-1'>
      {shown.map(({ k, n, warn }) => (
        <Badge key={`${warn}:${k}`} variant={warn ? 'warning' : 'info'} title={warn ? t('只提醒') : undefined}>{name(k)} ×{n}</Badge>
      ))}
      {all.length > max && <Badge variant='muted'>+{all.length - max}</Badge>}
    </span>
  )
}

// ─────────────────────────── 总览 ───────────────────────────

export function Overview({ types }: { types: RedactType[] }) {
  const [period, setPeriod] = useState<Period>('7d')
  const [flowTo, setFlowTo] = useState<RedactFlows['to']>('credential')
  const [flowFilter, setFlowFilter] = useState<{ key: string; upstream: string } | null>(null)
  const [filters, setFilters] = useState<RedactFilters>({ keyId: '', cred: '', upstream: '' })
  const from = useMemo(() => periodFrom(period), [period])
  const q = useGet<RedactSummary>(`/redact/summary${qs({ from, flow_to: flowTo })}`)
  const name = useTypeName(types)
  const names = useNames()
  const s = q.data

  return (
    <div className='grid gap-6'>
      <div className='flex flex-wrap items-center gap-3'>
        <Segmented size='sm' value={period} onChange={setPeriod} options={PERIODS.map((o) => ({ value: o.value, label: t(o.label) }))} />
        <Button variant='ghost' size='sm' className='text-muted-foreground' onClick={() => q.refetch()}><RefreshCw /> {t('刷新')}</Button>
      </div>
      {q.error && <ErrorAlert message={q.error.message} />}
      {!s && !q.error && <Skeleton className='h-48 rounded-xl' />}
      {s && (
        <>
          <StatRow>
            <Stat value={fmtInt(s.total)} label={t('遮掉')} sub={t('处敏感信息以占位符发往上游')} />
            <Stat value={fmtInt(s.requests)} label={t('涉及请求')} />
            <Stat value={fmtInt(s.values)} label={t('不同的值')} sub={t('按值记录开着时统计')} />
            <Stat value={fmtInt(s.warned)} label={t('只提醒')} tone={s.warned ? 'warning' : undefined} sub={t('原样发出、只计数')} />
          </StatRow>
          <div className='grid gap-4 lg:grid-cols-[2fr_1fr]'>
            <section className='rounded-xl border bg-card p-4'>
              <h2 className='mb-2 text-sm font-semibold'>{t('按天')}</h2>
              <DayChart s={s} from={from} />
            </section>
            <section className='grid content-start gap-3 rounded-xl border bg-card p-4'>
              <h2 className='text-sm font-semibold'>{t('按类型')}</h2>
              {Object.keys(s.by_type).length === 0 && Object.keys(s.by_warned).length === 0
                ? <p className='text-sm text-muted-foreground'>{t('这段时间没有命中')}</p>
                : <TypeChips counts={s.by_type} warned={s.by_warned} name={name} max={99} />}
              {Object.keys(s.by_source).length > 0 && (
                <p className='text-xs text-muted-foreground'>
                  {t('谁认出的：')}{sorted(s.by_source).map(([k, n]) => `${t(SOURCE_LABEL[k] ?? k)} ${fmtInt(n)}`).join(' · ')}
                </p>
              )}
            </section>
          </div>
          <FlowChart flows={s.flows} keyLabel={names.key} toLabel={flowTo === 'model' ? (id) => id : names.credName}
            onSelect={(key, upstream) => {
              const next = key === undefined || upstream === undefined ? null
                : flowFilter?.key === key && flowFilter.upstream === upstream ? null : { key, upstream }
              setFlowFilter(next)
              setFilters((f) => ({
                ...f,
                keyId: next?.key ?? '',
                upstream: flowTo === 'model' ? next?.upstream ?? '' : '',
                cred: flowTo === 'credential' ? next?.upstream ?? '' : '',
              }))
            }} />
          <div className='grid items-start gap-4 md:hidden'>
            <Rank title={t('来源（API Key）')} rank={s.by_key} label={names.key} />
            <ArrowRight className='mx-auto hidden size-5 self-center text-muted-foreground md:block' />
            {flowTo === 'model'
              ? <Rank title={t('去向（上游模型）')} rank={rankFromLinks(s.flows, 'to')} label={(id) => id} />
              : <Rank title={t('去向（上游凭证）')} rank={s.by_credential} label={names.credName} />}
          </div>
        </>
      )}
      <div className='flex flex-wrap items-center gap-2'>
        <span className='text-xs text-muted-foreground'>{t('连线右侧')}</span>
        <Segmented size='sm' value={flowTo} onChange={(v) => {
          setFlowTo(v as RedactFlows['to'])
          setFlowFilter(null)
          setFilters({ keyId: '', cred: '', upstream: '' })
        }} options={[{ value: 'credential', label: t('上游凭证@@flow') }, { value: 'model', label: t('上游模型') }]} />
        {flowFilter && (
          <Button variant='ghost' size='sm' onClick={() => {
            setFlowFilter(null)
            setFilters({ keyId: '', cred: '', upstream: '' })
          }}>{t('清除连线筛选')}</Button>
        )}
      </div>
      <Requests from={from} name={name} flowTo={flowTo} filters={filters}
        onFilter={(patch) => setFilters((f) => ({ ...f, ...patch }))}
        onFlowChange={(side, id) => {
          setFilters((f) => ({
            ...f,
            keyId: side === 'key' ? id ?? '' : f.keyId,
            cred: side === 'to' && flowTo === 'credential' ? id ?? '' : f.cred,
            upstream: side === 'to' && flowTo === 'model' ? id ?? '' : f.upstream,
          }))
          setFlowFilter(id ? { key: side === 'key' ? id : flowFilter?.key ?? '', upstream: side === 'key' ? flowFilter?.upstream ?? '' : id } : null)
        }} />
    </div>
  )
}

function DayChart({ s, from }: { s: RedactSummary; from: number }) {
  const option = useCallback((th: ChartTheme) => {
    // 补齐没有命中的天（按 UTC 天，与后端一致）
    const by = new Map(s.by_day.map((d) => [d.day, d]))
    const days: number[] = []
    for (let d = Math.floor(from / DAY) * DAY; d < s.to; d += DAY) days.push(d)
    const label = (d: number) => new Date(d).toLocaleDateString(getLang() === 'zh' ? 'zh-CN' : 'en-US', { month: 'numeric', day: 'numeric', timeZone: 'UTC' })
    return {
      ...baseOption(th),
      ...axes(th, days.map(label), (v: number) => fmtInt(v)),
      series: [
        { type: 'bar', name: t('遮掉'), barMaxWidth: 18, itemStyle: { color: th.palette[0], borderRadius: [3, 3, 0, 0] }, data: days.map((d) => by.get(d)?.total ?? 0) },
        { type: 'line', name: t('涉及请求'), smooth: true, symbolSize: 4, itemStyle: { color: th.palette[3] }, lineStyle: { width: 1.5, color: th.palette[3] },
          data: days.map((d) => by.get(d)?.requests ?? 0) },
      ],
    }
  }, [s, from])
  return <EChart option={option} height={200} />
}

function Rank({ title, rank, label }: { title: string; rank: RedactRank; label: (id: string) => string }) {
  const max = Math.max(1, ...rank.top.map((r) => r.total))
  return (
    <section className='rounded-xl border bg-card p-4'>
      <h2 className='mb-3 text-sm font-semibold'>{title}</h2>
      {rank.top.length === 0 && <p className='text-sm text-muted-foreground'>{t('没有数据')}</p>}
      <div className='grid gap-2'>
        {rank.top.map((r) => (
          <div key={r.id} className='grid grid-cols-[minmax(0,1fr)_auto] items-center gap-x-3 gap-y-1 text-sm'>
            <span className='truncate'>{r.id ? label(r.id) : t('（未知）')}</span>
            <span className='num text-muted-foreground'>{fmtInt(r.total)}</span>
            <div className='col-span-2 h-1.5 overflow-hidden rounded-full bg-secondary'>
              <div className='h-full rounded-full bg-primary' style={{ width: `${(r.total / max) * 100}%` }} />
            </div>
          </div>
        ))}
        {rank.other > 0 && <p className='text-xs text-muted-foreground'>{t('其余合计 {n}', { n: fmtInt(rank.other) })}</p>}
      </div>
    </section>
  )
}

function FlowChart({ flows, keyLabel, toLabel, onSelect }: {
  flows: RedactFlows
  keyLabel: (id: string) => string
  toLabel: (id: string) => string
  onSelect: (key?: string, upstream?: string) => void
}) {
  const sides = useMemo(() => ({
    from: new Set(flows.links.map((l) => l.from)),
    to: new Set(flows.links.map((l) => l.to)),
  }), [flows.links])
  const label = useCallback((id: string) => {
    if (id === 'other') return t('其他')
    if (sides.from.has(id) && !sides.to.has(id)) return keyLabel(id)
    if (!sides.from.has(id) && sides.to.has(id)) return toLabel(id)
    return flows.to === 'model' && id.startsWith('m') ? toLabel(id) : keyLabel(id)
  }, [flows.to, sides, keyLabel, toLabel])
  const option = useCallback((th: ChartTheme) => {
    const totals = new Map<string, number>()
    for (const l of flows.links) {
      totals.set(l.from, (totals.get(l.from) ?? 0) + l.total)
      totals.set(l.to, (totals.get(l.to) ?? 0) + l.total)
    }
    return {
      ...baseOption(th),
      tooltip: {
        trigger: 'item', backgroundColor: th.card, borderColor: th.border, borderWidth: 1, padding: [6, 10],
        textStyle: { color: th.fg, fontSize: 12 },
        formatter: (p: Record<string, unknown>) => {
          if (p.dataType === 'edge') {
            const d = p.data as RedactFlowLink
            return t('{from} → {to}：{n}', { from: label(d.from), to: label(d.to), n: fmtInt(d.total) })
          }
          return t('{name}：{n}', { name: label(String(p.name)), n: fmtInt(Number(p.value)) })
        },
        extraCssText: 'border-radius:8px;box-shadow:0 8px 24px rgba(0,0,0,.12);',
      },
      series: [{
        type: 'sankey', left: 8, right: 100, top: 8, bottom: 8, nodeWidth: 12, nodeGap: 10, layoutIterations: 0,
        data: [...totals.entries()].map(([name, value]) => ({ name, value, itemStyle: { color: th.palette[0] } })),
        links: flows.links,
        label: { color: th.muted, fontSize: 11, formatter: (p: Record<string, unknown>) => `${label(String(p.name))} · ${fmtInt(Number(p.value))}` },
        lineStyle: { color: 'gradient', opacity: 0.35, curveness: 0.5 },
        emphasis: { focus: 'adjacency' },
      }],
    }
  }, [flows, label])

  if (flows.links.length === 0) {
    return (
      <section className='hidden rounded-xl border bg-card p-4 md:block'>
        <h2 className='mb-2 text-sm font-semibold'>{t('来源 → 去向')}</h2>
        <p className='text-sm text-muted-foreground'>{t('这段时间没有数据')}</p>
      </section>
    )
  }
  return (
    <section className='hidden rounded-xl border bg-card p-4 md:block'>
      <h2 className='mb-2 text-sm font-semibold'>{t('来源 → 去向')}</h2>
      <EChart option={option} height={280} onSelect={(p) => {
        if (p.dataType === 'edge') {
          const d = p.data as RedactFlowLink
          onSelect(d.from, d.to)
        } else {
          const id = String(p.name)
          if (id === 'other') onSelect(undefined, undefined)
          else if (flows.to === 'model') onSelect(undefined, id)
          else onSelect(id, undefined)
        }
      }} />
      <p className='mt-2 text-xs text-muted-foreground'>{t('点连线或节点可筛选下方按请求列表；再点一次取消。')}</p>
    </section>
  )
}

function rankFromLinks(flows: RedactFlows, side: 'from' | 'to'): RedactRank {
  const by = new Map<string, number>()
  for (const l of flows.links) by.set(l[side], (by.get(l[side]) ?? 0) + l.total)
  const { top, rest } = [...by.entries()].sort((a, b) => b[1] - a[1])
    .reduce(({ top: acc, rest: cut }, [id, total]) => (
      id === 'other' || acc.length >= 8 ? { top: acc, rest: cut + total } : { top: [...acc, { id, total }], rest: cut }
    ), { top: [] as RedactRank['top'], rest: 0 })
  return { top, other: rest }
}

function Requests({ from, name, flowTo, filters, onFilter, onFlowChange }: {
  from: number
  name: (k: string) => string
  flowTo: RedactFlows['to']
  filters: RedactFilters
  onFilter: (patch: Partial<RedactFilters>) => void
  onFlowChange: (side: 'key' | 'to', id?: string) => void
}) {
  const names = useNames()
  const [group, setGroup] = useState<(typeof FILTERS)[number]['value']>('all')
  const [open, setOpen] = useState<string | null>(null)
  const { keyId, cred, upstream } = filters
  const list = useInfiniteQuery({
    queryKey: ['redact-requests', from, group, keyId, cred, upstream],
    initialPageParam: null as string | null,
    queryFn: ({ pageParam }) => api.get<{ items: RedactRequest[]; next_cursor: string | null }>(`/redact/requests${qs({
      from, group: group === 'all' ? undefined : group, key_id: keyId || undefined, credential: cred || undefined,
      upstream_model: upstream || undefined, cursor: pageParam, limit: 50,
    })}`),
    getNextPageParam: (last) => last.next_cursor,
  })
  const items = list.data?.pages.flatMap((p) => p.items) ?? []

  return (
    <section>
      <SectionTitle className='mt-0' actions={
        <div className='flex flex-wrap items-center gap-2'>
          <Segmented size='sm' value={group} onChange={setGroup} options={FILTERS.map((o) => ({ value: o.value, label: t(o.label) }))} />
          <SimpleSelect className='h-8 w-40' value={keyId || 'all'} onChange={(v) => onFlowChange('key', v === 'all' ? undefined : v)}
            options={[{ value: 'all', label: t('全部 Key') }, ...names.keys.map((k) => ({ value: k.id, label: k.name }))]} />
          <SimpleSelect className='h-8 w-40' value={cred || 'all'} onChange={(v) => (flowTo === 'credential' ? onFlowChange('to', v === 'all' ? undefined : v) : onFilter({ cred: v === 'all' ? '' : v }))}
            options={[{ value: 'all', label: t('全部上游') }, ...names.creds.map((c) => ({ value: c.id, label: c.name }))]} />
          {flowTo === 'model' && (
            <SimpleSelect className='h-8 w-40' value={upstream || 'all'} onChange={(v) => onFlowChange('to', v === 'all' ? undefined : v)}
              options={[{ value: 'all', label: t('全部上游模型') }, ...Array.from(new Set(items.map((r) => r.upstream_model).filter(Boolean) as string[]))
                .map((m) => ({ value: m, label: m }))]} />
          )}
        </div>
      }>{t('按请求')}</SectionTitle>
      {list.error && <ErrorAlert message={list.error.message} />}
      <div className='overflow-hidden rounded-xl border bg-card'>
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>{t('时间')}</TableHead>
              <TableHead>{t('Key → 上游 / 模型')}</TableHead>
              <TableHead>{t('类型')}</TableHead>
              <TableHead className='text-end'>{t('合计')}</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {items.map((r) => {
              const total = Object.values(r.redaction.types).reduce((a, b) => a + b, 0)
              return (
                <TableRow key={r.id} className='cursor-pointer' onClick={() => setOpen(r.id)}>
                  <TableCell className='whitespace-nowrap text-muted-foreground'>{fmtTime(r.ts)}</TableCell>
                  <TableCell className='max-w-80'>
                    <span className='truncate'>{names.key(r.key_id)}</span>
                    <span className='text-muted-foreground'> → {names.credName(r.credential)}{r.upstream_model ? ` / ${r.upstream_model}` : ''}</span>
                  </TableCell>
                  <TableCell><TypeChips counts={r.redaction.types} warned={r.redaction.warned} name={name} /></TableCell>
                  <TableCell className={cn('num text-end', !total && 'text-muted-foreground')}>{fmtInt(total)}</TableCell>
                </TableRow>
              )
            })}
          </TableBody>
        </Table>
        {!list.isLoading && items.length === 0 && <Empty>{t('这段时间没有脱敏的请求')}</Empty>}
        {list.isLoading && <Skeleton className='m-3 h-16' />}
        {list.hasNextPage && (
          <div className='border-t p-2 text-center'>
            <Button variant='ghost' size='sm' onClick={() => list.fetchNextPage()} disabled={list.isFetchingNextPage}>{t('加载更多')}</Button>
          </div>
        )}
      </div>
      <LogSheet id={open} onClose={() => setOpen(null)} />
    </section>
  )
}

// ─────────────────────────── 按值 ───────────────────────────

export function ByValue({ types, record }: { types: RedactType[]; record: boolean }) {
  const name = useTypeName(types)
  const names = useNames()
  const [kind, setKind] = useState('')
  const [text, setText] = useState('')
  const [search, setSearch] = useState('')
  const list = useInfiniteQuery({
    queryKey: ['redact-values', kind, search],
    initialPageParam: null as string | null,
    queryFn: ({ pageParam }) => api.get<{ items: RedactValue[]; next_cursor: string | null }>(`/redact/values${qs({
      kind: kind || undefined, q: search || undefined, cursor: pageParam, limit: 50,
    })}`),
    getNextPageParam: (last) => last.next_cursor,
  })
  const items = list.data?.pages.flatMap((p) => p.items) ?? []

  return (
    <div className='grid gap-4'>
      <p className='text-sm text-muted-foreground'>
        {t('每个被遮掉的值一行：不存原值，只存开头几个字符、长度与摘要（HMAC，用主密钥派生的钥匙算，只用来认出「同一个值」）。保留天数同请求日志，最多 10 万条。')}
      </p>
      {!record && <p className='text-sm text-warning'>{t('「脱敏记录」已关闭（在「要遮什么」的范围里打开），新的值不再记录。')}</p>}
      <form className='flex flex-wrap items-center gap-2' onSubmit={(e) => { e.preventDefault(); setSearch(text.trim()) }}>
        <SimpleSelect className='w-48' value={kind || 'all'} onChange={(v) => setKind(v === 'all' ? '' : v)}
          options={[{ value: 'all', label: t('全部类型') }, ...types.map((x) => ({ value: x.kind, label: name(x.kind) }))]} />
        <Input className='w-56' value={text} onChange={(e) => setText(e.target.value)} placeholder={t('按开头搜索，如 sk-')} />
        <Button type='submit' variant='outline'>{t('搜索')}</Button>
      </form>
      {list.error && <ErrorAlert message={list.error.message} />}
      <div className='overflow-hidden rounded-xl border bg-card'>
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>{t('类型')}</TableHead>
              <TableHead>{t('开头')}</TableHead>
              <TableHead className='text-end'>{t('长度')}</TableHead>
              <TableHead className='text-end'>{t('请求数')}</TableHead>
              <TableHead>{t('最近出现')}</TableHead>
              <TableHead>{t('最近的 Key → 上游')}</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {items.map((v) => (
              <TableRow key={v.id}>
                <TableCell><Badge variant='muted'>{name(v.kind)}</Badge></TableCell>
                <TableCell className='font-mono text-[13px]'>{v.head}…</TableCell>
                <TableCell className='num text-end'>{v.len}</TableCell>
                <TableCell className='num text-end'>{fmtInt(v.count)}</TableCell>
                <TableCell className='whitespace-nowrap text-muted-foreground' title={t('首次 {time}', { time: fmtTime(v.first_ts) })}>{fmtTime(v.last_ts)}</TableCell>
                <TableCell className='max-w-72 truncate text-muted-foreground'>{names.key(v.key_id)} → {names.credName(v.credential)}</TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
        {!list.isLoading && items.length === 0 && <Empty>{t('还没有记录')}</Empty>}
        {list.isLoading && <Skeleton className='m-3 h-16' />}
        {list.hasNextPage && (
          <div className='border-t p-2 text-center'>
            <Button variant='ghost' size='sm' onClick={() => list.fetchNextPage()} disabled={list.isFetchingNextPage}>{t('加载更多')}</Button>
          </div>
        )}
      </div>
    </div>
  )
}
