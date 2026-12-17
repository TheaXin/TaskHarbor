import Foundation
@main struct TodoTests{
 static func main() throws{
  let f=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data().write(to:f)
  defer{try? FileManager.default.removeItem(at:f)}
  let a=TodoStore(file:f)
  try a.add("缴费");try a.add("O'Brien 的课程")
  let all=try a.run();precondition(all.count==2 && all[0].title=="O'Brien 的课程")
  try a.change(all[0],title:"备课",done:false)
  do{try a.change(all[0],title:"旧版",done:true);fatalError()}catch TodoStore.Failure.conflict{}
  let b=TodoStore(file:f)
  let first=try b.run()[0];precondition(first.title=="备课")
  try b.change(first,title:first.title,done:true)
  let completed=try b.run()[0];precondition(completed.done)
  try b.change(completed,title:completed.title,done:false)
  let active=try a.run();precondition(active.count==2 && active.allSatisfy{!$0.done})
  print("PASS add, edit, conflict, complete, reopen, persist")
 }
}
