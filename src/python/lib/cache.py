#!/usr/bin/env python3
"""SQLite caching layer for LLM classifications (port of src/perl/lib/Cache.pm & DepCache.pm)."""

import hashlib
import sqlite3
from typing import Any, List, Optional
from text_norm import norm


class Cache:
    def __init__(
        self,
        kind: str,
        nkeys: int,
        nvals: int,
        path: str = '',
        model: str = '',
        prompt_path: str = '',
        prompt_hash: str = '',
        examples_path: str = '',
        examples_hash: str = '',
    ):
        if not kind or not kind.isidentifier():
            raise ValueError(f"Invalid kind: '{kind}'")
        self.kind = kind
        self.nkeys = nkeys
        self.nvals = nvals
        self.path = path
        self.model = model
        self.prompt_path = prompt_path
        self.prompt_hash = prompt_hash
        self.examples_path = examples_path
        self.examples_hash = examples_hash

        self._conn: Optional[sqlite3.Connection] = None
        self._namespace: Optional[str] = None
        self._init_db()

    def namespace(self) -> str:
        if self._namespace is not None:
            return self._namespace
        parts = [
            (self.model or '').lower(),
            self.prompt_hash or '',
            self.examples_hash or '',
        ]
        raw = '\x1f'.join(parts).encode('utf-8')
        self._namespace = hashlib.sha1(raw).hexdigest()
        return self._namespace

    def _init_db(self):
        if not self.path:
            return

        conn = sqlite3.connect(self.path)
        conn.execute('PRAGMA journal_mode=WAL;')
        conn.execute('PRAGMA busy_timeout=5000;')
        conn.execute('PRAGMA synchronous=NORMAL;')

        conn.execute(
            '''
            CREATE TABLE IF NOT EXISTS cache_kinds (
                kind TEXT PRIMARY KEY,
                nkeys INTEGER NOT NULL,
                nvals INTEGER NOT NULL
            )
            '''
        )

        cur = conn.execute('SELECT nkeys, nvals FROM cache_kinds WHERE kind = ?', (self.kind,))
        row = cur.fetchone()
        if row:
            rk, rv = row
            if rk != self.nkeys or rv != self.nvals:
                raise ValueError(
                    f"kind '{self.kind}' registered as ({rk},{rv}) but got ({self.nkeys},{self.nvals})"
                )
        else:
            conn.execute(
                'INSERT INTO cache_kinds (kind, nkeys, nvals) VALUES (?, ?, ?)',
                (self.kind, self.nkeys, self.nvals),
            )

        conn.execute(
            '''
            CREATE TABLE IF NOT EXISTS namespaces (
                namespace TEXT PRIMARY KEY,
                model TEXT NOT NULL,
                prompt_path TEXT NOT NULL,
                prompt_hash TEXT NOT NULL,
                examples_path TEXT NOT NULL,
                examples_hash TEXT NOT NULL,
                created_at DATETIME DEFAULT CURRENT_TIMESTAMP
            )
            '''
        )

        ns = self.namespace()
        conn.execute(
            '''
            INSERT OR IGNORE INTO namespaces
            (namespace, model, prompt_path, prompt_hash, examples_path, examples_hash)
            VALUES (?, ?, ?, ?, ?, ?)
            ''',
            (
                ns,
                self.model,
                self.prompt_path,
                self.prompt_hash,
                self.examples_path,
                self.examples_hash,
            ),
        )

        k_cols = ', '.join(f'k{i} TEXT NOT NULL' for i in range(self.nkeys))
        v_cols = ', '.join(f'v{i} TEXT' for i in range(self.nvals))
        table_name = f'cache_{self.kind}'

        v_sql_cols = f', {v_cols}' if v_cols else ''
        conn.execute(
            f'''
            CREATE TABLE IF NOT EXISTS {table_name} (
                namespace TEXT NOT NULL,
                {k_cols}
                {v_sql_cols},
                PRIMARY KEY (namespace, {', '.join(f'k{i}' for i in range(self.nkeys))})
            )
            '''
        )
        conn.commit()
        self._conn = conn

    def get(self, *keys: str) -> Optional[List[str]]:
        if len(keys) != self.nkeys:
            raise ValueError(f'expected {self.nkeys} keys, got {len(keys)}')
        if not self._conn:
            return None

        norm_keys = [norm(k) for k in keys]
        table_name = f'cache_{self.kind}'
        k_where = ' AND '.join(f'k{i} = ?' for i in range(self.nkeys))
        v_select = ', '.join(f'v{i}' for i in range(self.nvals))
        sql = f'SELECT {v_select} FROM {table_name} WHERE namespace = ? AND {k_where}'

        cur = self._conn.execute(sql, [self.namespace()] + norm_keys)
        row = cur.fetchone()
        if row is None:
            return None
        return list(row)

    def set(self, *args: Any):
        total_args = self.nkeys + self.nvals
        if len(args) != total_args:
            raise ValueError(f'expected {total_args} args, got {len(args)}')
        if not self._conn:
            return

        keys = args[:self.nkeys]
        vals = args[self.nkeys:]

        norm_keys = [norm(k) for k in keys]
        vals_str = [str(v) if v is not None else '' for v in vals]

        table_name = f'cache_{self.kind}'
        k_cols = ', '.join(f'k{i}' for i in range(self.nkeys))
        v_cols = ', '.join(f'v{i}' for i in range(self.nvals))
        k_cols_sql = f', {k_cols}' if k_cols else ''
        v_cols_sql = f', {v_cols}' if v_cols else ''
        placeholders = ', '.join(['?'] * (1 + self.nkeys + self.nvals))

        sql = f'''
            INSERT OR REPLACE INTO {table_name}
            (namespace{k_cols_sql}{v_cols_sql})
            VALUES ({placeholders})
        '''
        self._conn.execute(sql, [self.namespace()] + norm_keys + vals_str)
        self._conn.commit()


class DepCache(Cache):
    """Shim for department cache: 3 keys, 2 vals."""
    def __init__(self, **kwargs):
        if not kwargs.get('model'):
            raise ValueError('model required')
        if not kwargs.get('prompt_hash'):
            raise ValueError('prompt_hash required')
        kwargs.setdefault('kind', 'dep')
        kwargs.setdefault('nkeys', 3)
        kwargs.setdefault('nvals', 2)
        super().__init__(**kwargs)