import type { MobileSyncAdapter, AdapterContext, WireRecord, PullContext, PullPosition, PullChange } from '../types'
import { toIsoVersion } from '../types'

type CommentRow = {
  id: string
  entity_id: string
  body: string
  updated_at: Date | string
  author_name: string | null
}

function toWire(row: CommentRow): WireRecord {
  const version = toIsoVersion(row.updated_at) as string
  return {
    id: row.id,
    version,
    updatedAt: version,
    deletedAt: null,
    customerId: row.entity_id,
    body: row.body,
    authorName: row.author_name,
  }
}

/**
 * customers.comment <-> OM CustomerComment (customer_comments).
 * Writes go through OM commands customers.comments.create/update/delete, never
 * straight to the table. Reads use SQL scoped to tenant + organization.
 * PoC limitation: the read does not decrypt fields (fine while field encryption is off).
 */
export const customerCommentAdapter: MobileSyncAdapter = {
  entityType: 'customers.comment',
  readOnly: false,

  async load(ctx: AdapterContext, serverId: string): Promise<WireRecord | null> {
    const rows = (await ctx.em.execute(
      `select c.id, c.entity_id, c.body, c.updated_at, u.name as author_name
         from customer_comments c
         left join users u on u.id = c.author_user_id
        where c.id = ? and c.tenant_id = ? and c.organization_id = ? and c.deleted_at is null`,
      [serverId, ctx.scope.tenantId, ctx.scope.organizationId],
    )) as CommentRow[]
    const row = rows[0]
    return row ? toWire(row) : null
  },

  async pullChanges(ctx: PullContext, after: PullPosition | null, limit: number): Promise<PullChange[]> {
    const params: unknown[] = [ctx.scope.tenantId, ctx.scope.organizationId]
    let afterSql = ''
    if (after) {
      afterSql = 'and (c.updated_at, c.id) > (?::timestamptz, ?::uuid)'
      params.push(after.ts, after.id)
    }
    params.push(limit)
    const rows = (await ctx.em.execute(
      `select c.id, c.entity_id, c.body, c.updated_at, u.name as author_name,
              to_char(c.updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') as ts
         from customer_comments c
         left join users u on u.id = c.author_user_id
        where c.tenant_id = ? and c.organization_id = ? and c.deleted_at is null ${afterSql}
        order by c.updated_at, c.id
        limit ?`,
      params,
    )) as Array<CommentRow & { ts: string }>
    return rows.map((row) => ({ ts: row.ts, id: row.id, record: toWire(row) }))
  },

  async create(ctx, payload) {
    const { result } = await ctx.commandBus.execute<unknown, { commentId?: string; id?: string }>(
      'customers.comments.create',
      {
        input: {
          tenantId: ctx.scope.tenantId,
          organizationId: ctx.scope.organizationId,
          entityId: payload.customerId,
          body: payload.body,
        },
        ctx: ctx.commandCtx,
      },
    )
    const id = result?.commentId ?? result?.id
    if (!id) throw new Error('customers.comments.create returned no id')
    return id
  },

  async update(ctx, serverId, payload) {
    const input: Record<string, unknown> = {
      id: serverId,
      tenantId: ctx.scope.tenantId,
      organizationId: ctx.scope.organizationId,
    }
    if ('body' in payload) input.body = payload.body
    await ctx.commandBus.execute('customers.comments.update', { input, ctx: ctx.commandCtx })
  },

  async delete(ctx, serverId) {
    await ctx.commandBus.execute('customers.comments.delete', {
      input: { id: serverId, body: { id: serverId }, query: { id: serverId } },
      ctx: ctx.commandCtx,
    })
  },
}
