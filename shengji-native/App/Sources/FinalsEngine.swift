import Foundation
import JavaScriptCore

struct FinalsSource: Codable, Hashable {
    let label: String
    let quote: String
    let seconds: Double?
    let courseId: String?
    let lesson: String?
    let part: Int?
    let t: Double?
}

struct FinalsItem: Codable, Identifiable, Hashable {
    let id, subject, kind, type, title, prompt, answer, focus: String
    let steps, tips, checks: [String]
    let priority, minutes: Int
    let source: FinalsSource
}

struct FinalsDeck: Codable {
    var subjects: [String] = []
    var items: [FinalsItem] = []
}

// Only this closed list of scalar fields can ever be encoded in a progress POST.
struct FinalsValue: Codable, Equatable {
    var level: Int?
    var attempts: Int?
    var misses: Int?
    var last: String?
    var day: String?
    var due: String?
    var star: Bool?
    var date: String?
    var minutes: Int?
}

struct FinalsState {
    let level, attempts, misses: Int
    let last, day, due: String
    let star: Bool
    var weak: Bool { attempts > 0 && (last == "again" || last == "hard" || level == 0) }
    var mastered: Bool { attempts >= 3 && level >= 3 && last == "good" }

    init(_ v: FinalsValue?) {
        level = v?.level ?? 0
        attempts = v?.attempts ?? 0
        misses = v?.misses ?? 0
        last = v?.last ?? ""
        day = v?.day ?? ""
        due = v?.due ?? ""
        star = v?.star ?? false
    }
}

enum FinalsError: Error {
    case http(Int), engine, pack, response, disk
}

// JavaScriptCore only runs signed bundle code. All untrusted input crosses as a
// string argument to JSON.parse, never as JavaScript source or a native callback.
final class FinalsEngine {
    private let js: JSContext

    init() throws {
        guard let context = JSContext() else { throw FinalsError.engine }
        js = context
        for name in ["finals-plan", "finals-courses"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "js")
                    ?? Bundle.main.url(forResource: name, withExtension: "js", subdirectory: "Resources"),
                  let script = try? String(contentsOf: url, encoding: .utf8) else { throw FinalsError.engine }
            context.evaluateScript(script)
            guard context.exception == nil else { throw FinalsError.engine }
        }
        context.evaluateScript(Self.bridge)
        guard context.exception == nil else { throw FinalsError.engine }
    }

    private static let bridge = #"""
    function sjCourse(raw,id) {
      const course=JSON.parse(raw);
      if (course.id!==id) throw Error();
      return JSON.stringify(FinalCourses.fromCourse(course).map(x=>({
        focus:'',tips:[],steps:[],checks:[],...x
      })));
    }
    function sjPack(raw) {
      const d=JSON.parse(raw), ids=new Set();
      const strings=a=>Array.isArray(a)&&a.every(s=>typeof s==='string');
      if(d.format!=='sj-personal-1'||!Array.isArray(d.items)||!d.items.length||d.items.length>2000||
         !strings(d.subjects)||d.subjects.length>120||d.subjects.some(x=>x.length>120)||
         !Array.isArray(d.lessons)||!Number.isFinite(d.duration)||d.duration<0) throw Error();
      const items=d.items.map(x=>{
        if(typeof x.id!=='string'||!/^i_[a-f0-9]{24}$/.test(x.id)||ids.has(x.id)||
           !d.subjects.includes(x.subject)||!['practice','theory'].includes(x.kind)||
           !['type','title','prompt','answer','focus'].every(k=>typeof x[k]==='string')||
           !['steps','tips','checks'].every(k=>strings(x[k]))||
           !Number.isInteger(x.minutes)||x.minutes<1||x.minutes>120) throw Error();
        ids.add(x.id);
        const {label,quote,lesson,seconds}=x.source;
        if(typeof lesson!=='string'||!/^s\d+$/.test(lesson)||typeof label!=='string'||
           typeof quote!=='string'||!Number.isFinite(seconds)||seconds<0||seconds>Number.MAX_SAFE_INTEGER) throw Error();
        const priority=Number.isSafeInteger(x.priority)&&x.priority>0?Math.min(3,x.priority):1;
        const {id,subject,kind,type,title,prompt,answer,focus,steps,tips,checks,minutes}=x;
        return {id,subject,kind,type,title,prompt,answer,focus,steps,tips,checks,minutes,priority,
                source:{label,quote,lesson,seconds}};
      });
      return JSON.stringify({subjects:d.subjects,items});
    }
    function sjPlan(raw,progress,dates,day,budget) {
      const items=JSON.parse(raw), states=JSON.parse(progress);
      for(const x of items) if(states[x.id]?.day===day) budget-=x.minutes;
      return JSON.stringify(FinalPlan.plan(items,states,JSON.parse(dates),day,Math.max(0,budget)).map(x=>x.id));
    }
    function sjGrade(raw,result,day) {
      return JSON.stringify(FinalPlan.grade(JSON.parse(raw),result,day));
    }
    function sjDays(a,b) {return FinalPlan.days(a,b)}
    """#

    private func invoke<T: Decodable>(_ name: String, _ args: [Any], as: T.Type) throws -> T {
        js.exception = nil
        guard let value = js.objectForKeyedSubscript(name)?.call(withArguments: args),
              js.exception == nil, value.isString, let string = value.toString() else {
            throw FinalsError.engine
        }
        return try JSONDecoder().decode(T.self, from: Data(string.utf8))
    }

    private func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    // Plan inputs intentionally omit all material and all written answers.
    private struct Slot: Encodable {
        let id, subject, kind: String
        let priority, minutes: Int
    }
    private var slots = "[]"
    func prepare(_ items: [FinalsItem]) throws {
        slots = try json(items.map {
            Slot(id: $0.id, subject: $0.subject, kind: $0.kind, priority: $0.priority, minutes: $0.minutes)
        })
    }

    func plan(_ states: [String: FinalsValue], dates: [String: String], day: String, budget: Int) throws -> [String] {
        try invoke("sjPlan", [slots, try json(states), try json(dates), day, budget], as: [String].self)
    }

    func grade(_ previous: FinalsValue?, result: String, day: String) throws -> FinalsValue {
        try invoke("sjGrade", [try json(previous), result, day], as: FinalsValue.self)
    }

    func days(_ day: String, _ target: String) -> Int? {
        js.exception = nil
        guard let value = js.objectForKeyedSubscript("sjDays")?.call(withArguments: [day, target]),
              value.isNumber, value.toDouble().isFinite else { return nil }
        return Int(exactly: value.toDouble())
    }

    // Identical to finals-ui.js tagFor. Iterate Unicode code points, not graphemes.
    static func examKey(_ subject: String) -> String {
        var a: UInt32 = 2166136261
        var b: UInt32 = 5381
        for scalar in subject.unicodeScalars {
            a = (a ^ scalar.value) &* 16777619
            b = (b &* 33) ^ scalar.value
        }
        return String(format: "e_%08x%08x", a, b)
    }

    func course(_ data: Data, id: String) throws -> [FinalsItem] {
        guard let raw = String(data: data, encoding: .utf8) else { throw FinalsError.response }
        return try invoke("sjCourse", [raw, id], as: [FinalsItem].self)
    }

    static func personal(_ url: URL) throws -> FinalsDeck {
        guard url.isFileURL else { throw FinalsError.pack }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard try handle.seekToEnd() <= 4_000_000 else { throw FinalsError.pack }
        try handle.seek(toOffset: 0)
        guard let data = try handle.read(upToCount: 4_000_001) else { throw FinalsError.pack }
        return try personalData(data)
    }

    static func personalData(_ data: Data) throws -> FinalsDeck {
        guard data.count <= 4_000_000,
              let raw = String(data: data, encoding: .utf8) else { throw FinalsError.pack }
        return try FinalsEngine().invoke("sjPack", [raw], as: FinalsDeck.self)
    }
}
