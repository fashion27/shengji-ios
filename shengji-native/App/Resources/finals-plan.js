// Only calendar dates and explicit self-ratings enter this planner. No network or storage.
(() => {
  'use strict';
  const DAY = 86400000;
  const INTERVAL = [1, 1, 3, 7, 14, 30];
  const MAX_DATE = Date.UTC(9999, 11, 31) / DAY;

  function today() {
    const d = new Date();
    const pad = n => String(n).padStart(2, '0');
    return String(d.getFullYear()).padStart(4, '0') + '-' + pad(d.getMonth()+1) + '-' + pad(d.getDate());
  }

  // UTC is only the conversion scale for date labels. A DST transition is still one study day.
  function ordinal(day) {
    if (typeof day !== 'string' || !/^\d{4}-\d\d-\d\d$/.test(day) || day.startsWith('0000')) return NaN;
    const t = Date.parse(day + 'T00:00:00Z');
    return Number.isFinite(t) && new Date(t).toISOString().slice(0,10) === day ? t / DAY : NaN;
  }
  const days = (from, to) => ordinal(to) - ordinal(from);
  const dateLabel = n => new Date(Math.min(MAX_DATE,n) * DAY).toISOString().slice(0,10);
  const count = n => Number.isSafeInteger(n) && n > 0 ? n : 0;
  const levelOf = s => Math.min(5, count(s?.level));
  const attempted = s => count(s?.attempts) > 0;

  function grade(prev, result, day = today()) {
    const now = ordinal(day);
    if (!Number.isFinite(now)) throw new RangeError('复习日期无效');
    if (!['again','hard','good'].includes(result)) throw new RangeError('复习结果无效');
    const previous = attempted(prev) ? ordinal(prev.day) : NaN;
    if (previous > now) throw new RangeError('已有更晚的复习记录，请检查日期');
    const repeat = previous === now;
    let level = attempted(prev) ? levelOf(prev) : 0;
    // 同一天继续练习仍记次数，但不连升等级，不把订正当作隔天回忆成功。
    if (result === 'again') level = 0;
    else if (result === 'hard') level = Math.min(2, Math.max(0, level - (repeat ? 0 : 1)));
    else if (!repeat) level = Math.min(5, level + 1);
    let due = dateLabel(now + (result === 'good' ? INTERVAL[level] : 1));
    if (repeat && ordinal(prev.due) > now && prev.due < due) due = prev.due;
    const prior = count(prev?.attempts);
    const attempts = Math.min(Number.MAX_SAFE_INTEGER, prior + 1);
    const misses = Math.min(attempts, Math.min(count(prev?.misses), prior) + Number(result === 'again'));
    return {level,attempts,misses,last:result,day,due,star:prev?.star === true};
  }

  function isWeak(s) {
    return attempted(s) && (s.last === 'again' || s.last === 'hard' || levelOf(s) === 0);
  }
  function mastered(s) {
    return count(s?.attempts) >= 3 && levelOf(s) >= 3 && s.last === 'good';
  }

  // 只列新题、到期题、考前最后两天尚未回顾的题。已过的考试不再加权。
  function plan(items, states = {}, exams = {}, day = today(), budget = 30) {
    const now = ordinal(day);
    let left = Math.floor(Number(budget));
    if (!Array.isArray(items) || !Number.isFinite(now) || !Number.isFinite(left) || left < 1) return [];
    const ids = new Set(), queues = new Map();
    for (const item of items) {
      if (!item || !item.id || ids.has(item.id) ||
          !Number.isSafeInteger(item.minutes) || item.minutes < 1 || item.minutes > left) continue;
      ids.add(item.id);
      const s = states?.[item.id], last = ordinal(s?.day);
      if (attempted(s) && last >= now) continue;
      const until = ordinal(exams?.[item.subject]) - now;
      const finalPass = until >= 0 && until <= 2 && last < now + until - 2;
      const due = ordinal(s?.due);
      if (attempted(s) && due > now && !finalPass) continue;
      const group = !attempted(s) ? 'new' : isWeak(s) ? 'weak' : 'review';
      const priority = Math.min(3, count(item.priority) || 1);
      const urgency = until >= 0 && until <= 14 ? Math.round(40 / (1 + until / 3)) : 0;
      const late = attempted(s) && due < now ? Math.min(18, (now-due) * 2) : 0;
      const score = urgency + late + priority * 5 + (s?.star ? 5 : 0) + (group === 'weak' ? 16 : 0);
      const key = JSON.stringify([item.subject,item.kind,group]);
      if (!queues.has(key)) queues.set(key, []);
      queues.get(key).push({item,group,score});
    }

    // 每轮只比较各队首。装不下的实操不拆短，时间不足时仍可安排较短的任务。
    for (const q of queues.values()) q.sort((a,b) => b.score - a.score).reverse();
    const result = [], load = new Map();
    let prev = null, fresh = 0;
    while (left > 0 && queues.size) {
      let best = null, bestScore = -Infinity;
      // 积压的错题不能长期淹没新题。新题不足计划三分之一时补偿薄弱和逾期的权重，
      // 保留考试、优先级、科目和时长约束。第一项仍按原优先级选择。
      const needFresh = fresh * 3 < result.length;
      for (const [key,q] of queues) {
        while (q.length && q[q.length-1].item.minutes > left) q.pop();
        if (!q.length) { queues.delete(key); continue; }
        const next = q[q.length-1];
        const {subject,kind} = next.item;
        const score = next.score + (needFresh && next.group === 'new' ? 34 : 0)
          - (load.get(subject) || 0)
          - (prev && prev.item.subject === subject ? 10 : 0)
          - (prev && prev.item.kind === kind ? 8 : 0)
          - (prev && prev.group === next.group ? 18 : 0);
        if (score > bestScore) { bestScore = score; best = q; }
      }
      if (!best) break;
      prev = best.pop();
      if (prev.group === 'new') fresh++;
      const {subject,minutes} = prev.item;
      load.set(subject, (load.get(subject) || 0) + 14 + minutes);
      left -= minutes;
      result.push(prev.item);
    }
    return result;
  }

  const api = Object.freeze({today,days,grade,isWeak,mastered,plan});
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else globalThis.FinalPlan = api;
})();
