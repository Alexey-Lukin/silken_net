// SPDX-License-Identifier: AGPL-3.0-or-later
const PAGE = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Silken Net: an open radio dendrometer</title>
<meta name="description" content="An open radio dendrometer for research plots. Design stage: nothing on a tree yet.">
<style>
:root{color-scheme:light dark;--bg:#f6f8f3;--ink:#16261c;--soft:#4c6153;--line:#cfdacb;--link:#17653b}
@media (prefers-color-scheme:dark){:root{--bg:#0c1d14;--ink:#dcebd8;--soft:#9db8a2;--line:#24402f;--link:#8fd6a4}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--ink);font:18px/1.6 "Avenir Next","Segoe UI",system-ui,sans-serif}
main{max-width:720px;margin:0 auto;padding:56px 24px 72px}
header{display:flex;gap:24px;align-items:center;margin-bottom:36px}
header svg{width:84px;height:84px;flex:none}
.name{margin:0;color:var(--soft);font-size:16px}
h1{margin:4px 0 0;font-size:34px;line-height:1.2;font-weight:600;text-wrap:balance}
h2{margin:40px 0 8px;padding-top:24px;border-top:1px solid var(--line);font-size:21px;font-weight:600}
p{margin:0 0 14px}
a{color:var(--link);text-underline-offset:3px}
a:focus-visible{outline:2px solid var(--link);outline-offset:3px}
@media (max-width:560px){body{font-size:17px}main{padding-top:36px}header{flex-direction:column;align-items:flex-start;gap:18px}header svg{width:64px;height:64px}h1{font-size:28px}}
</style>
</head>
<body>
<main>
<header>
<svg viewBox="0 0 64 64" aria-hidden="true"><rect width="64" height="64" rx="14" fill="#050607"/><path d="M32 10 54 32 32 54 10 32Z" fill="none" stroke="#10b981" stroke-width="5"/><path d="M32 21 43 32 32 43 21 32Z" fill="#10b981"/></svg>
<div><p class="name">Silken Net</p><h1>An open radio dendrometer for people who measure trees</h1></div>
</header>
<p>A tree stem shrinks by day, swells at night and, in season, grows. I am designing an instrument that records this on a few chosen trees of a plot, keeps every reading in its own memory and sends it by radio, so that nobody has to walk out and read it by hand.</p>
<h2>What exists today</h2>
<p>No instrument yet. Nothing is on a tree, and no node firmware has run on a chip. What runs is software: the server on simulated data, and the firmware tests on a computer.</p>
<h2>What comes next</h2>
<p>Planned for spring 2027: one pine, two instruments. My logger, still without a radio, is to stand beside a factory-made TOMST point dendrometer. From May to August 2027 I compare the two by <a href="https://github.com/Alexey-Lukin/silken_net/blob/main/docs/protocols/hardware/pilot_comparison_en.md">a pass/fail rule written before any data</a>. The pine is not agreed yet.</p>
<h2>What was cut</h2>
<p>An earlier design had a fuel cell in the tree, a token economy and several blockchains. I removed them in November and December 2026. There is no token, and nobody is paid for a tree. One piece stays in the plan: a weekly hash of the data on Ethereum, so that a later rewrite would show.</p>
<h2>Who is behind it</h2>
<p>One person, Oleksii Lukin, working with an AI agent and paying for it from a day job. The code, the hardware files and the documents are open on <a href="https://github.com/Alexey-Lukin/silken_net">GitHub</a>; most documents are in Ukrainian.</p>
<p>If you measure trees, tell me what is wrong with the comparison above: <a href="mailto:hello@silkennet.com">hello@silkennet.com</a></p>
</main>
</body>
</html>`;

const HEADERS = {
  "content-type": "text/html; charset=utf-8",
  "content-security-policy": "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  "x-content-type-options": "nosniff",
  "referrer-policy": "no-referrer",
};

export default {
  fetch(request) {
    if (new URL(request.url).pathname !== "/") return new Response("Not found", { status: 404 });
    return new Response(PAGE, { headers: HEADERS });
  },
};
