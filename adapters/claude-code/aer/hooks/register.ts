import type { Register } from 'claude-code'
// Installed alongside this file by scripts/aer-claude-adapter.mjs (copied from src/).
import { decideTurn, planStep, logRecord } from './lib/aer-claude-core.mjs'

type Decision = ReturnType<typeof decideTurn>

export const register: Register = (on, options) => {
  const mode = options?.mode
  const wantLog = options?.log === true
  let current: { turnId: string; decision: Decision } | undefined // main loop only; dropped at turn end

  on('turn.start', async ($, e, next) => {
    try {
      if (e.agentId === undefined) {
        const envLevel = await $.env.get('CLAUDE_CODE_EFFORT_LEVEL')
        current = { turnId: e.turnId, decision: decideTurn({ text: e.text, mode, envLevel }) }
      }
    } catch {
      current = undefined // fall back to the original configuration
    }
    return next(e)
  })

  on('turn.step', async function* ($, e, next) {
    let sent = e
    try {
      if (e.agentId === undefined && current && current.turnId === e.turnId) {
        const plan = planStep({ decision: current.decision, hostEffort: e.effort })
        if (plan.action === 'apply' && plan.effort) sent = { ...e, effort: plan.effort as 'low' | 'medium' | 'high' | 'xhigh' | 'max' }
        if (wantLog) {
          const prev = ((await $.store.get('aer-log')) as unknown[] | undefined) ?? []
          const rec = logRecord({ turnId: e.turnId, index: e.index, decision: current.decision, hostEffort: e.effort, plan })
          await $.store.set('aer-log', [...prev, rec].slice(-200))
        }
      }
    } catch {
      sent = e // fall back: original request untouched
    }
    yield* next(sent)
  })

  on('turn.complete', ($, e, next) => {
    if (e.agentId === undefined) current = undefined
    return next(e)
  })
}
