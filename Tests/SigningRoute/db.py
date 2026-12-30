"""Exact synthetic SQLite identities. Does not sign an app or open Feather's actual Core Data store."""
import sqlite3
import sys
import uuid

db, verb, kind, raw = sys.argv[1:]
assert kind in ("imported", "signed", "explicit-worker")
key = str(uuid.UUID(raw))
with sqlite3.connect(db) as cx:
    cx.execute("pragma synchronous=full")
    cx.execute("create table if not exists facts(kind text, id text, primary key(kind,id))")
    if verb == "record":
        cx.execute("insert into facts values (?,?)", (kind,key))
    elif verb == "remove":
        cx.execute("delete from facts where kind=? and id=?", (kind,key))
    else:
        assert verb in ("has","count")
        result = cx.execute("select count(*) from facts where kind=? and id=?" if verb=="has"
                            else "select count(*) from facts where kind=?", (kind,key) if verb=="has" else (kind,)).fetchone()[0]
        print(result)
