"""Fault-inject SQLITE_FULL within a tiny, owned SQLite fixture; never fill the host disk."""
import sqlite3
import sys
import tempfile
from pathlib import Path

action, raw, sentinel = sys.argv[1:]
db = Path(raw).resolve()
root = Path(tempfile.gettempdir()).resolve()
if (action not in ('create', 'verify') or db.name != 'Probe.sqlite' or
        db.parent.name != 'sqlite-fixture' or db.parent.parent.parent != root or
        not db.parent.parent.name.startswith('Feather-synthetic-store-')):
    raise RuntimeError('Only the isolated test fixture is accepted')
if action == 'create':
    assert not db.exists()
    with sqlite3.connect(db) as connection:
        connection.execute('CREATE TABLE probe(value TEXT NOT NULL)')
        connection.execute('INSERT INTO probe VALUES(?)', (sentinel,))
        connection.commit()
        pages = connection.execute('PRAGMA page_count').fetchone()[0]
        assert connection.execute(f'PRAGMA max_page_count={pages}').fetchone()[0] == pages
        try:
            connection.execute('INSERT INTO probe VALUES(zeroblob(1048576))')
            connection.commit()
            raise AssertionError('database must reject the oversized transaction')
        except sqlite3.OperationalError as exc:
            # sqlite_errorcode is available in Python 3.11+. Older hosts still
            # receive SQLite's standard FULL message from the actual failed write.
            code = getattr(exc, 'sqlite_errorcode', None)
            assert (code == 13 if code is not None else 'full' in str(exc).lower()), (code, str(exc))
            connection.rollback()
    connection.close()
assert db.is_file()
with sqlite3.connect(db.as_uri() + '?mode=ro', uri=True) as reader:
    assert reader.execute('SELECT value FROM probe').fetchall() == [(sentinel,)]
    assert reader.execute('PRAGMA integrity_check').fetchall() == [('ok',)]
reader.close()
