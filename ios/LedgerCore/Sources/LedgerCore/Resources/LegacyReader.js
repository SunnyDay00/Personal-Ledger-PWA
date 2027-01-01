// Invoked only by the native migration coordinator in its private WKContentWorld.
// Never initialise Dexie, start the old app, upgrade a store, or use a network API.
async function readLegacy(request) {
    const supported = ['FinanceDB_v9', 'FinanceDB_v8', 'FinanceDB_v7', 'FinanceDB_v6',
        'FinanceDB_v5', 'FinanceDB_v4', 'FinanceDB_v3', 'FinanceDB'];
    const keys = ['lastLedgerId', 'personal-ledger-stats-mode', 'personal-ledger-search-history',
        'personal-ledger-ai-active-conversation', 'personal-ledger-exchange-rates:CNY', 'debugMode'];
    const tables = ['ledgers', 'transactions', 'categories', 'categoryGroups', 'settings',
        'operationLogs', 'backupLogs', 'images', 'pending_uploads', 'syncQueue',
        'aiConfig', 'aiConversations', 'aiMessages'];
    const primary = ['ledgers', 'transactions', 'categories', 'categoryGroups', 'settings'];
    const fail = reason => { throw new Error(reason); };
    if (location.protocol !== 'capacitor:' || location.host !== 'localhost') fail('origin');
    if (localStorage.getItem('ledger-account-reset-pending') === '1') fail('resetPending');
    const legacy = 'ledger_app_v1';
    const databases = await indexedDB.databases();
    if (databases.some(d => /^FinanceDB/.test(d.name) && !supported.includes(d.name))) fail('unknownDatabase');
    async function using(name, operation) {
        if (!supported.includes(name) || !databases.some(db => db.name === name)) fail('missing');
        const db = await new Promise((resolve, reject) => {
            const open = indexedDB.open(name);
            open.onupgradeneeded = () => open.transaction.abort();
            open.onerror = () => reject(new Error('open'));
            open.onsuccess = () => resolve(open.result);
        });
        try {
            if (db.version > 50) fail('unknownVersion');
            return await operation(db);
        } finally { db.close(); }
    }
    const read = req => new Promise((resolve, reject) => {
        req.onsuccess = () => resolve(req.result);
        req.onerror = () => reject(new Error('read'));
    });
    function localRows(table) {
        const state = JSON.parse(localStorage.getItem(legacy) || 'null');
        if (!state || typeof state !== 'object' || Array.isArray(state)) fail('invalidState');
        if (table === 'settings') return state.settings ? [{ key: 'main', value: state.settings }] : [];
        const rows = state[table] ?? [];
        if (!Array.isArray(rows)) fail('invalidRows');
        return rows;
    }
    if (request.op === 'manifest') {
        const sources = [];
        for (const name of supported) {
            if (!databases.some(db => db.name === name)) continue;
            await using(name, async db => {
                const stores = Array.from(db.objectStoreNames);
                if (stores.some(t => !tables.includes(t))) fail('unknownTable');
                const counts = {};
                // Issue counts synchronously before returning to the event loop.
                if (stores.length) {
                    const tx = db.transaction(stores, 'readonly');
                    await Promise.all(stores.map(async t => {
                        const store = tx.objectStore(t);
                        const expected = ['settings','images','pending_uploads'].includes(t) ? 'key' : 'id';
                        if (store.keyPath !== expected) fail('unknownKey');
                        counts[t] = await read(store.count());
                    }));
                }
                sources.push({ name, version:db.version, counts });
            });
        }
        if (!sources.some(s => Object.values(s.counts).some(n => n > 0)) && localStorage.getItem(legacy) !== null) {
            const counts = {};
            for (const t of [...primary,'operationLogs','backupLogs']) counts[t] = localRows(t).length;
            sources.push({ name:legacy, version:1, counts });
        }
        const preferences = {};
        for (const key of keys) {
            const value = localStorage.getItem(key);
            if (value !== null) preferences[key] = value;
        }
        // Missing FinanceDB alone cannot establish a new install. Expose no unknown keys.
        const emptyOrigin = databases.length === 0 && localStorage.length === 0;
        return JSON.stringify({sources,preferences,...(emptyOrigin ? {emptyOrigin:true} : {})});
    }
    const { source, table, after, offset, id } = request;
    if (!tables.includes(table)) fail('table');
    const pageSize = 64;
    function record(value, key) {
        if (typeof key !== 'string' || !key.length || (value.id ?? value.key) !== key) fail('identity');
        if (table === 'images' || table === 'pending_uploads') {
            const { blob, ...meta } = value;
            if (!(blob instanceof Blob) || !blob.size) fail('missingBlob');
            if (meta.size !== undefined && meta.size !== blob.size) fail('size');
            return { id:key, value:meta, bytes:blob.size, mime:blob.type };
        }
        return { id:key, value };
    }
    if (source === legacy) {
        if (request.op !== 'page') fail('unsupported');
        const rows = localRows(table);
        const index = after === null ? 0 : rows.findIndex(r => (r.id ?? r.key) === after) + 1;
        if (after !== null && index === 0) fail('changed');
        return JSON.stringify(rows.slice(index,index+pageSize).map(r => record(r,r.id ?? r.key)));
    }
    return using(source, async db => {
        const store = db.transaction(table, 'readonly').objectStore(table);
        if (request.op === 'chunk' && ['images','pending_uploads'].includes(table)) {
            const { blob } = await read(store.get(id));
            if (!Number.isSafeInteger(offset) || offset < 0 || offset >= blob.size) fail('offset');
            const bytes = new Uint8Array(await blob.slice(offset,offset+196608).arrayBuffer());
            let binary = '';
            for (let i=0;i<bytes.length;i+=8192) binary += String.fromCharCode(...bytes.subarray(i,i+8192));
            return btoa(binary);
        }
        if (request.op !== 'page') fail('operation');
        return new Promise((resolve,reject) => {
            const rows = [];
            const cursor = store.openCursor(after === null ? null : IDBKeyRange.lowerBound(after,true));
            cursor.onerror = () => reject(new Error('cursor'));
            cursor.onsuccess = () => {
                try {
                    const c = cursor.result;
                    if (c) rows.push(record(c.value,c.primaryKey));
                    if (!c || rows.length === pageSize) resolve(JSON.stringify(rows));
                    else c.continue();
                } catch (error) { reject(error); }
            };
        });
    });
}
