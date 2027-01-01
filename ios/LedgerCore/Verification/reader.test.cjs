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
    const localStorage = {get length(){return saved.size}, getItem:key=>saved.get(key) ?? null};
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
test("Only a verified empty origin can offer new installation confirmation",async()=>{
    const f=fixture();
    assert.equal((await f.manifest()).emptyOrigin,true);
    f.saved.set("unknown-preference","private");
    const traces=await f.manifest();
    assert.equal(traces.emptyOrigin,undefined);
    assert.ok(!JSON.stringify(traces).includes("private"));
    f.saved.clear();
    await f.create("other",1,{});
    assert.equal((await f.manifest()).emptyOrigin,undefined);
    const emptyStore=fixture();
    await emptyStore.create(source,50,{ledgers:[]});
    assert.equal((await emptyStore.manifest()).emptyOrigin,undefined);
    assert.equal((await emptyStore.indexedDB.databases()).length,1);
});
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
test("Assistant migration preserves the selected chat, empty key, traces and message status",async()=>{
    const f=fixture();
    const pref="personal-ledger-ai-active-conversation";
    const tables={
        ledgers:[{id:"life"}],
        settings:[{key:"main",value:{aiConfig:{apiKey:"",updatedAt:160}}}],
        aiConfig:[{id:"main",apiKey:"old-fixture",updatedAt:120}],
        aiConversations:[
            {id:"a",title:"支出",defaultLedgerId:"life",createdAt:1,updatedAt:9,
                contextSummary:"摘要",summarizedThroughMessageId:"m0",extra:"unchanged"},
            {id:"b",title:"收入",defaultLedgerId:"life",createdAt:10,updatedAt:11}
        ],
        aiMessages:[
            {id:"m0",conversationId:"a",role:"user",status:"complete",content:"开销",createdAt:2},
            {id:"m1",conversationId:"a",role:"assistant",status:"complete",content:"零笔",createdAt:3,
                queryTraces:[{tool:"find_transactions",label:"交易",ledgerNames:["生活"],
                    dateRange:"本月",filters:["餐饮"],recordCount:0,truncated:false}]},
            {id:"m2",conversationId:"b",role:"assistant",status:"cancelled",content:"已停止生成",createdAt:11}
        ]
    };
    await f.create(source,50,tables);
    f.saved.set(pref,"a");
    const before=await f.manifest();
    assert.equal(before.preferences[pref],"a");
    for (const [table,expected] of Object.entries(tables)) {
        assert.equal(before.sources[0].counts[table],expected.length);
        const rows=await f.invoke({op:"page",source,table,after:null});
        assert.deepEqual(rows.map(row=>row.value),expected);
    }
    assert.deepEqual(await f.manifest(),before);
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
