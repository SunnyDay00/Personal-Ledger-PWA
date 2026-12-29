// Simulator-only fixture app. Its source is outside the shipping target.
import SwiftUI
import WebKit

@main struct SeedApp: App {
    var body: some Scene {
        WindowGroup { WriterView() }
    }
}
struct WriterView: UIViewRepresentable {
    func makeCoordinator() -> Writer { Writer() }
    func makeUIView(context:Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(context.coordinator,forURLScheme:"capacitor")
        let view = WKWebView(frame:.zero,configuration:config)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url:URL(string:"capacitor://localhost/")!))
        return view
    }
    func updateUIView(_ view: WKWebView, context:Context) {}
}
@MainActor final class Writer:NSObject,WKURLSchemeHandler,WKNavigationDelegate {
    func webView(_ webView:WKWebView,start task:WKURLSchemeTask) {
        let data = Data("<html>Preparing test data</html>".utf8)
        task.didReceive(URLResponse(url:task.request.url!,mimeType:"text/html",expectedContentLength:data.count,textEncodingName:"utf-8"))
        task.didReceive(data)
        task.didFinish()
    }
    func webView(_ webView:WKWebView,stop task:WKURLSchemeTask) {}
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!) {
        let code = #"""
        const tables = ['ledgers','settings','transactions','categories','categoryGroups','images','pending_uploads'];
        const db = await new Promise((resolve,reject) => {
            const open = indexedDB.open('FinanceDB_v9',50);
            open.onupgradeneeded = () => {
                for (const name of tables) open.result.createObjectStore(name,{keyPath:['settings','images','pending_uploads'].includes(name)?'key':'id'});
            };
            open.onerror = () => reject(open.error);
            open.onsuccess = () => resolve(open.result);
        });
        const now = Date.now();
        const tx = db.transaction(tables,'readwrite');
        const done = new Promise((ok,fail)=>{ tx.oncomplete=()=>ok(true); tx.onabort=()=>fail(tx.error); });
        tx.objectStore('ledgers').put({id:'demo',name:'日常账本',themeColor:'#007AFF',ledgerType:'accounting',displayCurrency:'CNY',createdAt:now});
        tx.objectStore('settings').put({key:'main',value:{defaultLedgerId:'demo',themeMode:'auto',budget:{enabled:true,displayType:'month',notifyThreshold:80,targets:{month:{expense:5000,income:0}}}}});
        const labels = [['咖啡','Coffee','午后拿铁',26],['交通','Train','地铁通勤',6],['午餐','Utensils','番茄牛肉面',32.5],['购物','ShoppingBag','日用品',198],['工资','Briefcase','本月工资',8600],['房租','Home','公寓',2300]];
        labels.forEach(([name,icon,note,amount],i)=>{
            const type = i===4?'income':'expense';
            const categoryId='c'+i;
            tx.objectStore('categories').put({id:categoryId,ledgerId:'demo',type,name,icon,order:i});
            tx.objectStore('transactions').put({id:'t'+i,ledgerId:'demo',type,categoryId,note,amount,attachments:i===0?['test-image']:[],createdAt:now,date:now-i*3600000});
        });
        const blob = new Blob(['fixture'], {type:'image/png'});
        tx.objectStore('pending_uploads').put({key:'test-image',blob,createdAt:now});
        await done;
        db.close();
        return 'ok';
        """#
        webView.callAsyncJavaScript(code,arguments:[:],in:nil,in:.page,completionHandler: { result in
            let folder = URL.documentsDirectory
            do {
                let value = try result.get()
                guard (value as? String) == "ok" else { throw URLError(.cannotParseResponse) }
                try Data("ok".utf8).write(to:folder.appending(path:"seeded"))
            } catch {
                try? Data(error.localizedDescription.utf8).write(to:folder.appending(path:"seed-error"))
            }
        })
    }
}
