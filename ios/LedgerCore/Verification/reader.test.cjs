// Offline fixtures only. No browser, framework build, or user storage.
const {test} = require("node:test");
const assert = require("node:assert/strict");
const {IDBFactory, IDBKeyRange} = require("fake-indexeddb");
const {readFileSync} = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const script = readFileSync(path.join(__dirname,"../Sources/LedgerCore/Resources/LegacyReader.js"),"utf8");

function fixture() {
    const indexedDB = new IDBFactory();
    const saved = new Map();
    const location = {protocol:"capacitor:", host:"localhost"};
    const localStorage = {getItem:key=>saved.get(key) ?? null};
    const context = vm.createContext({indexedDB, IDBKeyRange, location, localStorage, Blob, btoa});
    vm.runInContext(script,context);
    const call = args=>context.readLegacy(args);
    const invoke = async args=>JSON.parse(await call(args));
    const manifest = ()=>invoke({op:"manifest"});
    async function create(name,version,tables) {
        const req = indexedDB.open(name,version);
        return new Promise((resolve,reject)=>{
            req.onerror = ()=>reject(req.error);
            req.onupgradeneeded = ()=>{
                for(const [table,rows] of Object.entries(tables)) {
                    const keyPath = ["images","pending_uploads","settings"].includes(table) ? "key":"id";
                    const store = req.result.createObjectStore(table,{keyPath});
                    for (const row of rows) store.add(row);
                }
            };
            req.onsuccess = ()=>{ req.result.close(); resolve(); };
        });
    }
    return {saved,location,indexedDB,create,call,invoke,manifest};
}

const source = "FinanceDB_v9";
test("Missing databases, old cleanup and wrong origin do not create any data",async()=>{
    const f=fixture();
    assert.deepEqual((await f.manifest()).sources,[]);
    await assert.rejects(f.invoke({op:"page",source,table:"transactions",after:null}),/missing/);
    assert.equal((await f.indexedDB.databases()).length,0);
    f.saved.set("ledger-account-reset-pending","1");
    await assert.rejects(f.manifest(),/resetPending/);
    f.location.host="other";
    await assert.rejects(f.manifest(),/origin/);
});
test("Native IndexedDB 50, paginated primary keys, tombstones and local-only preferences",async()=>{
    const f=fixture();
    const entries=Array.from({length:131},(_,i)=>({id:"tx"+String(i).padStart(3,"0"),amount:i/100,
        isDeleted:i===70,ledgerId:"l",note:"测试",tradeKeys:[{id:"example",value:"sample"}]}));
    await f.create(source,50,{ledgers:[{id:"l"}],transactions:entries,
        syncQueue:[{id:"transaction:tx070",operation:"delete",updatedAt:111}]});
    f.saved.set("personal-ledger-search-history","[]");
    const before=await f.manifest();
    assert.equal(before.sources[0].version,50);
    assert.equal(before.sources[0].counts.transactions,131);
    assert.equal(before.preferences["personal-ledger-search-history"],"[]");
    const got=[];
    do {
        const page=await f.invoke({op:"page",source,table:"transactions",after:got.at(-1)?.id??null});
        assert.ok(page.length<=64);
        if (!page.length) break;
        got.push(...page.map(item=>item.value));
    } while(got.length<=entries.length);
    assert.deepEqual(got,entries);
    assert.deepEqual(before,await f.manifest());
});
test("Pending-only images survive in bounded chunks even when display cache is empty",async()=>{
    const f=fixture();
    const bytes=Buffer.alloc(520013);
    for(let i=0;i<bytes.length;i++)bytes[i]=i%251;
    const table="pending_uploads",id="blob";
    await f.create(source,50,{ledgers:[{id:"l"}],images:[],pending_uploads:[
        {key:id,createdAt:33,blob:new Blob([bytes],{type:"image/png"})}
    ]});
    const [meta]=await f.invoke({op:"page",source,table,after:null});
    assert.deepEqual(meta,{id,value:{key:id,createdAt:33},bytes:bytes.length,mime:"image/png"});
    const parts=[];
    for(let offset=0;offset<meta.bytes;offset+=196608) {
        parts.push(Buffer.from(await f.call({op:"chunk",source,table,id,offset}),"base64"));
    }
    assert.deepEqual(Buffer.concat(parts),bytes);
    await assert.rejects(f.call({op:"chunk",source,table,id,offset:meta.bytes}),/offset/);
});
test("Fallback localStorage state and multiple legacy indexes keep their provenance",async()=>{
    const f=fixture();
    const old={ledgers:[{id:"old"}],settings:{themeMode:"dark"},transactions:[{id:"1"}]};
    f.saved.set("ledger_app_v1",JSON.stringify(old));
    const local=(await f.manifest()).sources[0];
    assert.equal(local.name,"ledger_app_v1");
    const [record]=await f.invoke({op:"page",source:local.name,table:"settings",after:null});
    assert.deepEqual(record.value,{key:"main",value:old.settings});
    await f.create("FinanceDB_v7",10,{ledgers:old.ledgers});
    await f.create(source,50,{ledgers:[{id:"new"}]});
    assert.deepEqual((await f.manifest()).sources.map(s=>s.name),[source,"FinanceDB_v7"]);
});
test("Unrecognised versions and tables fail closed",async()=>{
    const f=fixture();
    await f.create(source,60,{ledgers:[]});
    await assert.rejects(f.manifest(),/unknownVersion/);
    const g=fixture();
    await g.create(source,50,{future:[]});
    await assert.rejects(g.manifest(),/unknownTable/);
});
