'use strict';

// 只转换已取回的课程详情。原始课次、转写、题卡和复习进度均只读。
(() => {
  const clean = value => typeof value === 'string' ? value.trim() : '';
  const array = value => Array.isArray(value) ? value : [];
  const brief = (value, n) => {
    const text = Array.from(value.slice(0, 2 * n + 1));
    return text.length > n ? text.slice(0, n - 1).join('') + '…' : text.join('');
  };
  const startStamp = /^\[(?:(\d{1,3}):)?(\d{1,3}):([0-5]\d)\](?:\s+|$)/;
  const endRef = /\s+(\[(?:\d{1,3}:)?\d{1,3}:[0-5]\d\]|第\d+行)$/;
  const history = /^(?:\[(?:\d+:)?\d+:\d{2}\]\s+)?课堂问答，待核实|课堂提问（(?:历史回答，待核实|未作答)）$/;
  const action = /单击|双击|点击|右键|拖动|拖拽|选中|按住|快捷键|新建|设置参数|添加关键帧|创建图层|导入素材|导出视频|编写|写出代码|运行程序|\b(?:Ctrl|Shift|Alt|Cmd|Command)\s*\+/i;
  const tool = /软件|上机|编程|程序设计|后期制作|实操|实训|剪辑实务|After Effects|Premiere|Blender|Photoshop|Python|Illustrator|\b(?:AE|PR|PS|C4D)\b/i;
  const topic = /关键帧|时间轴|图层|合成|蒙版|遮罩|调色|转场|导出|渲染|快捷键|表达式|镜头|帧率|函数|循环|列表|字典|条件分支|变量|异常处理|文件读写|数据类型/;
  const shortcut = /(?:Ctrl|Control|Alt|Shift|Option|Cmd|Command)(?:\s*\+\s*(?:Ctrl|Control|Alt|Shift|Option|Cmd|Command)){0,3}\s*\+\s*(?:Space|Enter|Tab|Delete|Esc|F\d{1,2}|[A-Z0-9])(?![A-Z0-9])/i;
  const parameter = /(?<![\d.])[-+−]?\d{1,6}(?:\.\d{1,5})?\s*(?:fps|px|ms|kHz|Hz|mm|帧|像素|毫秒|秒|度|%|％|°)(?![A-Z\d])/i;
  const important = /考试|必考|考点|重点|易错|注意|作业|要求/;

  // 四个 32 位种子，输出固定长度的本地标识。非鉴权用途。
  function itemKey(courseId, question, answer) {
    const input = JSON.stringify([courseId, question, answer]);
    const state = [0x811c9dc5, 0x9e3779b9, 0x243f6a88, 0x85ebca6b];
    for (let i = 0; i < input.length; i++) {
      const c = input.charCodeAt(i);
      for (let j = 0; j < state.length; j++) {
        const v = Math.imul(state[j] ^ c, 0x01000193);
        state[j] = v ^ (v >>> 13);
      }
    }
    return 'i_' + state.map(n => (n >>> 0).toString(16).padStart(8, '0')).join('');
  }

  // 课堂提问使用段内秒数，不能从引文或课名里的时间反推。
  function markTime(parts, part, t) {
    if (!Number.isInteger(part) || part < 0 || !Number.isFinite(t) || t < 0) return {};
    const matches = parts.filter(p => p?.part === part);
    if (matches.length !== 1) return {};
    const p = matches[0];
    if (!Number.isFinite(p.seconds) || p.seconds <= t) return {};
    const result = {part, t};
    const priorOK = parts.slice(0,parts.indexOf(p)).every(row => Number.isFinite(row?.seconds) && row.seconds>0);
    if (priorOK && Number.isFinite(p.offset) && p.offset >= 0) result.seconds = p.offset + t;
    return result;
  }

  // 自动整理的时间头取自逐字稿，精度仅到整秒。跨两个分段的那一秒不猜段号。
  function stampTime(ref, lesson) {
    const match = startStamp.exec(ref);
    if (!match || (match[1] && +match[2] >= 60)) return {};
    const seconds = +(match[1] || 0) * 3600 + +match[2] * 60 + +match[3];
    if (seconds > 604800) return {};
    if (!lesson) return {seconds};
    const parts = array(lesson.parts);
    const hits = parts.filter(p => Number.isFinite(p?.offset) && p.offset >= 0 &&
      p.offset < seconds + 1 && Number.isFinite(p.seconds) && p.seconds > 0 &&
      seconds * 1000 < Math.round((p.offset + p.seconds) * 1000));
    if (hits.length !== 1) return {};
    const p = hits[0];
    const pos = markTime(parts, p.part, seconds - p.offset);
    return pos.seconds===undefined ? {} : pos;
  }

  function kindOf(text, isSoftware) {
    if (action.test(text)) return 'practice';
    if (isSoftware && /如何|怎样|怎么|操作|实现|调节|参数|命令|菜单|步骤|调试|演示/.test(text)) return 'practice';
    return 'theory';
  }

  // 从整理文本生成回忆盲题，数字、单位和快捷键保留在答案中。
  function recall(text, kind, index) {
    const practical = kind === 'practice';
    const match = topic.exec(text);
    const title = match ? match[0] : (practical ? '操作' : '要点') + ' ' + index;
    const parts = /^(?:[-*]\s*)?([^。！？；：\n]{2,16}?)(是指|就是|指的是|指|表示|是|用于|包括|分为|由|：)(.{3,})/.exec(text);
    let prompt;
    if (parts && !/^\d+$/.test(parts[1])) {
      prompt = '请补全「' + parts[1] + parts[2] + '____」。';
    } else {
      const chars = Array.from(text);
      const seed = chars.slice(0, Math.min(15, Math.floor(chars.length * 0.42))).join('');
      const hint = seed ? '从「' + seed + '…」开始，' : '';
      prompt = hint + (practical ? '独立复现本段操作，再和记录核对。' : '回忆这段内容，试着用自己的话讲清楚。');
    }
    return {title, prompt};
  }

  function fromCourse(course) {
    if (!course || !clean(course.id) || course.removed) return [];
    const courseId = clean(course.id);
    const label = brief(clean(course.title) || clean(course.subject) || '未命名课次', 120);
    const subject = brief(clean(course.subject) || label, 80);
    const isSoftware = tool.test(subject + ' ' + label);
    const lesson = course.lesson;
    const parts = array(lesson?.parts);
    const items = [], seen = new Map();
    function add(item, quote, location, key = item.prompt) {
      const id = itemKey(courseId, key, item.answer);
      const source = {courseId,label,quote:brief(quote,320),...location};
      const old = seen.get(id);
      if (old) {
        if (old.source.part===undefined && old.source.seconds===undefined &&
            (source.part!==undefined || source.seconds!==undefined)) old.source=source;
        return;
      }
      const entry = {id,subject,...item,source};
      seen.set(id,entry);
      items.push(entry);
    }

    // 先读原始问答，以便和后续自测卡重复时保留真实段号、精确时刻和待核对提示。
    function question(q, a, source, location, historical) {
      q = clean(q); a = clean(a);
      if (!q || !a || q === a || /^(?:未听到明确提问|没听清问题|未作答)/.test(q)) return;
      const kind = kindOf(q, isSoftware);
      const practical = kind === 'practice';
      const type = historical ? '课堂问答 · 待核对' : practical ? '实操自测' : '知识自测';
      const title = brief(q.replace(/\s+/g,' '), 22);
      const item = {kind,type,title,prompt:q,answer:a,minutes:practical ? 5 : 2,
        priority:important.test(q) ? 3 : 2};
      if (historical) item.tips = ['历史回答仅作参考，请对照这节课的原文。'];
      if (practical) item.checks = ['不看答案完成操作', '对照记录检查结果'];
      add(item,source,location);
    }
    for (const m of array(lesson?.marks)) {
      if (!m || !['answer','followup'].includes(m.kind || 'answer') || clean(m.error)) continue;
      const basis = clean(m.basis);
      question(m.question,m.answer,'课堂问答，待核实' + (basis ? ' · 原标注 ' + basis : ''),
        markTime(parts,m.part,m.t),true);
    }
    for (const card of array(course.cards)) {
      if (!card || card.kind === 'gate_no' || clean(card.error)) continue;
      const source = clean(card.source);
      if (source.endsWith('课堂提问（未作答）')) continue;
      const historical = history.test(source) || card.part != null || card.t != null;
      const location = historical ? markTime(parts,card.part,card.t) : stampTime(source,lesson);
      question(card.q,card.a,historical && !history.test(source) ? '课堂问答，待核实 · ' + source : source,location,historical);
    }

    // worker.py 的「第 N 行」从完整文本计数，保留原来的开头空行。
    const transcript = clean(course.transcript) ? course.transcript : clean(lesson?.transcript);
    const lines = transcript.split(/\r\n|[\n\r\v\f\x1c-\x1e\x85\u2028\u2029]/);
    const byTime = new Map();
    for (const line of lines) {
      const stamp = startStamp.exec(line.trim());
      if (!stamp) continue;
      const token = stamp[0].trim();
      byTime.set(token,byTime.has(token) ? '' : line.trim());
    }
    function sourceLine(ref) {
      const line = /^第(\d+)行$/.exec(ref);
      return line ? clean(lines[Number(line[1])-1]) : byTime.get(ref);
    }
    function evidence(ref) {
      return sourceLine(ref) || (ref ? '整理记录 · ' + ref : '整理记录 · 待核对');
    }
    // 只将能在对应转写行逐字找到的组合键或数值挖空，不根据软件名猜快捷键。
    let drillCount = 0;
    function drill(text, ref, line = sourceLine(ref)) {
      if (drillCount >= 8) return;
      if (!line || line.length>12000 || /不是|并非|不应|不要|不能|不对|改为|改成|应当是|刚才说错|更正|作废/.test(line)) return;
      for (const [rx,type] of [[shortcut,'快捷键回忆'],[parameter,'参数复现']]) {
        if (drillCount >= 8) return;
        const found = rx.exec(text);
        if (!found) continue;
        const answer = found[0];
        // 「24 fps」不应匹配「124 fps」，「Ctrl+S」不应取自「Shift+Ctrl+S」。
        const matches = Array.from(line.matchAll(new RegExp(rx.source, 'ig')));
        if (!matches.length || matches.some(x=>x[0]!==answer)) continue;
        const blank = text.replaceAll(answer, '____');
        if (blank.replace(/[_\s]/g,'').length < 2) continue;
        const center = line.indexOf(answer), start = Math.max(0,center-80);
        const quote = line.slice(start, center+answer.length+90);
        add({kind:'practice',type,title:topic.exec(blank)?.[0] || type,
          prompt:'请补全并实际操作「'+blank+'」。',answer,minutes:2,priority:2,
          checks:['先独立完成，再核对原句。']},quote,stampTime(ref,lesson));
        drillCount++;
      }
    }
    let section = '', steps = [], n = 0;
    const known = new Set(items.map(x => x.answer));
    function flush() {
      if (!steps.length) return;
      for (let i=0; i<steps.length; i+=5) {
        const group = steps.slice(i,i+5);
        const actions = group.map(x => x.text);
        const answer = actions.join('\n');
        const title = topic.exec(answer)?.[0] || '步骤复现';
        const cue = brief(actions[0],16);
        const prompt = actions.length>1 ? '从「' + cue + '」开始，按顺序独立复现这 ' + actions.length + ' 步。'
          : recall(actions[0],'practice',++n).prompt;
        add({kind:'practice',type:'操作复现',title,prompt,answer,steps:actions,
          checks:['检查操作顺序和设置','对照课堂记录复核最终结果'],
          tips:[actions.length>1?'定位对应第一步，按顺序核对课堂记录。':'整理内容需与原件核对。'],minutes:actions.length*2+2,priority:3},
          evidence(group[0].ref),stampTime(group[0].ref,lesson),'操作复现');
      }
      steps = [];
    }
    for (const value of clean(course.summary).split(/\r?\n/)) {
      const heading = /^##\s+(.+)$/.exec(value.trim());
      if (heading) {flush();section=heading[1].trim();continue;}
      const row = /^(?:[-*+]|\d+[.、])\s+(.+)$/.exec(value.trim());
      if (!row || !['知识要点','操作步骤','作业与待办'].includes(section)) continue;
      const ref = endRef.exec(row[1])?.[1] || '';
      const text = row[1].replace(endRef,'').trim();
      if (!text) continue;
      if (section==='操作步骤' || (section==='知识要点' && (isSoftware || action.test(text)))) drill(text,ref);
      if (section === '操作步骤') {steps.push({text,ref});continue;}
      if (known.has(text)) continue;
      const kind=kindOf(text,isSoftware);
      if (section === '作业与待办' && kind !== 'practice') continue;
      known.add(text);
      add({kind,type:kind==='practice' ? '操作回忆' : '要点回忆',
        ...recall(text,kind,++n),answer:text,minutes:kind==='practice'?5:2,
        priority:important.test(text) ? 3 : 2,tips:['整理内容需与原件核对。']},
        evidence(ref),stampTime(ref,lesson),'要点回忆');
    }
    flush();
    if (items.length) return items;

    // 未整理的长课只取少量分布在不同位置的原文片段，不用历史回答补写答案。
    const outline = clean(lesson?.outline);
    const fallback = transcript || outline;
    const isOutline = outline && fallback === outline;
    const excerpts = [];
    let inQuestions = false;
    for (const part of fallback.split(/\r?\n/)) {
      const line = part.trim();
      if (/^#{1,6}\s/.test(line)) {inQuestions=/^#{1,6}\s*(?:🙋\s*)?课堂提问$/.test(line);continue;}
      if (inQuestions || !line || /^—— 第 \d+ 段 ——$/.test(line) || /^【片段】/.test(line)) continue;
      const prefix = isOutline ? '' : startStamp.exec(line)?.[0] || '';
      const text = line.slice(prefix.length).replace(/^(?:[A-Z]|S\d+)[：:]\s*/,'').trim();
      if (!text || text.length<4 || /^[\d\s.,?!。？！]+$/.test(text)) continue;
      // 无换行的长文本也覆盖前、中、后部。只有原始行首能携带课次时间。
      const chars = Array.from(text);
      const windows = Math.min(5, Math.ceil(chars.length / 180));
      for (let i=0;i<windows;i++) {
        const start = Math.floor(i * chars.length / windows);
        const stop = Math.min(Math.floor((i+1)*chars.length/windows),start+180);
        const excerpt = chars.slice(start,stop).join('').trim();
        if (!excerpt || known.has(excerpt)) continue;
        known.add(excerpt);
        excerpts.push({excerpt,prefix:i===0?prefix:'',whole:windows===1});
      }
    }
    const count = Math.min(excerpts.length,5);
    for(let i=0;i<count;i++){
      const {excerpt,prefix,whole} = excerpts[Math.round(i*(excerpts.length-1)/Math.max(1,count-1))];
      const kind = kindOf(excerpt,isSoftware);
      const type = isOutline ? '提纲回忆 · 待核对' : '片段回忆';
      if (!isOutline && whole && kind==='practice') drill(excerpt,prefix,excerpt);
      add({kind,type,...recall(excerpt,kind,i+1),answer:excerpt,minutes:kind==='practice'?4:2,priority:1,
           tips:[isOutline?'提纲仅作回忆线索，请核对原课。':'对照原文自评，不作标准答案。']},
          prefix+excerpt,stampTime(prefix,lesson),'原文片段');
    }
    return items;
  }
  const api = Object.freeze({fromCourse});
  if (typeof module === 'object' && module.exports) module.exports = api;
  else globalThis.FinalCourses = api;
})();
