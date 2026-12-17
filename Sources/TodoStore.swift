import Foundation
import SQLite3

struct TodoItem:Identifiable,Equatable {
    let id:String
    let title:String
    let done:Bool
}
struct TodoStore {
    let file:URL
    enum Failure:Error { case storage, conflict }
    func run(_ sql:String="SELECT id,title,done FROM widget_todos ORDER BY rowid DESC",_ values:[String]=[]) throws -> [TodoItem] {
        var db:OpaquePointer?, stmt:OpaquePointer?
        defer {sqlite3_finalize(stmt); sqlite3_close(db)}
        guard sqlite3_open_v2(file.path,&db,SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,nil)==SQLITE_OK else{throw Failure.storage}
        sqlite3_busy_timeout(db,250)
        guard sqlite3_exec(db,"CREATE TABLE IF NOT EXISTS widget_todos(id TEXT PRIMARY KEY,title TEXT NOT NULL,done INTEGER NOT NULL DEFAULT 0)",nil,nil,nil)==SQLITE_OK,
              sqlite3_prepare_v2(db,sql,-1,&stmt,nil)==SQLITE_OK else{throw Failure.storage}
        for (i,v) in values.enumerated() {
            guard sqlite3_bind_text(stmt,Int32(i+1),v,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self))==SQLITE_OK else{throw Failure.storage}
        }
        var rows=[TodoItem]()
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_DONE:
                if !values.isEmpty && sqlite3_changes(db) != 1 {throw Failure.conflict}
                return rows
            case SQLITE_ROW:
                rows.append(TodoItem(id:String(cString:sqlite3_column_text(stmt,0)),title:String(cString:sqlite3_column_text(stmt,1)),done:sqlite3_column_int(stmt,2) != 0))
            default:throw Failure.storage
            }
        }
    }
    func add(_ title:String)throws {
        _=try run("INSERT INTO widget_todos(id,title) VALUES(?,?)",[UUID().uuidString,title])
    }
    func change(_ item:TodoItem,title:String,done:Bool)throws {
        _=try run("UPDATE widget_todos SET title=?,done=? WHERE id=? AND title=? AND done=?",[title,done ? "1":"0",item.id,item.title,item.done ? "1":"0"])
    }
}
