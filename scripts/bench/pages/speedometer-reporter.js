// Added to Speedometer's first page by the benchmark's local server. Waits for the run to finish,
// then sends the score to the server on 127.0.0.1. It also counts how often the page was hidden or
// out of focus while it ran: a browser slows a page it thinks nobody is looking at, and a score
// taken that way doesn't count.
(function () {
    var run = window.benchRun || "";
    var samples = 0, hidden = 0, unfocused = 0;
    var started = performance.now();

    function post(kind, body) {
        fetch("/report?kind=" + kind + "&run=" + encodeURIComponent(run), { method: "POST", body: JSON.stringify(body), keepalive: true }).catch(function () {});
    }
    function text(id) {
        var element = document.getElementById(id);
        return element ? element.textContent.trim() : "";
    }

    addEventListener("load", function () {
        var facts = { vis: document.visibilityState, focus: document.hasFocus(), w: innerWidth, h: innerHeight, engine: navigator.userAgent };
        var data = navigator.userAgentData;
        if (!data || !data.getHighEntropyValues) return post("started", facts);
        // The full Chromium version; the plain user agent string only has the major number.
        data.getHighEntropyValues(["fullVersionList"]).then(function (values) {
            facts.engine = values.fullVersionList.map(function (brand) { return brand.brand + "/" + brand.version; }).join(";");
            post("started", facts);
        }, function () { post("started", facts); });
    });

    var timer = setInterval(function () {
        samples++;
        if (document.visibilityState !== "visible") hidden++;
        if (!document.hasFocus()) unfocused++;
        var client = globalThis.benchmarkClient;
        if (!client || !client._hasResults || client._isRunning) return;
        clearInterval(timer);
        var score = client._metrics && client._metrics.Score;
        var summary = document.getElementById("summary");
        post("result", {
            score: text("result-number"),
            confidence: text("confidence-number"),
            state: summary ? summary.className : "",
            mean: score && typeof score.mean === "number" ? score.mean : null,
            delta: score && typeof score.delta === "number" ? score.delta : null,
            iterations: score && score.values ? score.values.length : null,
            seconds: (performance.now() - started) / 1000,
            samples: samples, hidden: hidden, unfocused: unfocused,
            w: innerWidth, h: innerHeight,
        });
    }, 1000);
})();
