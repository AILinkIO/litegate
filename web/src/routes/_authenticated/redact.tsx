import { createFileRoute } from '@tanstack/react-router'
import { AdminOnly } from '@/components/admin-only'
import { Redact } from '@/features/redact'

export const Route = createFileRoute('/_authenticated/redact')({
  component: () => <AdminOnly><Redact /></AdminOnly>,
})
