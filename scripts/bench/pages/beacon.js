// Tells the benchmark's local server that this page has loaded, and a few seconds later whether
// the page thinks it is on screen. Nothing leaves this Mac: the address is the server on 127.0.0.1.
(function () {
    var run = new URLSearchParams(location.search).get("run") || "";
    var page = document.documentElement.getAttribute("data-page") || location.pathname;

    function send(kind, extra) {
        var fields = { run: run, page: page, kind: kind, vis: document.visibilityState, w: innerWidth, h: innerHeight, dpr: devicePixelRatio };
        for (var key in extra || {}) fields[key] = extra[key];
        fetch("/beacon?" + new URLSearchParams(fields), { cache: "no-store", keepalive: true }).catch(function () {});
    }

    addEventListener("load", function () {
        send("load");
        // The Chromium version the browser is built on (the plain user agent string only has the major number).
        var data = navigator.userAgentData;
        if (data && data.getHighEntropyValues) {
            data.getHighEntropyValues(["fullVersionList"]).then(function (values) {
                var brands = values.fullVersionList.map(function (brand) { return brand.brand + "/" + brand.version; });
                send("engine", { engine: brands.join(";") });
            }, function () { send("engine", { engine: navigator.userAgent }); });
        } else {
            send("engine", { engine: navigator.userAgent });
        }
        setTimeout(function () { send("state"); }, 5000);
    });
})();
