/*
 * The head every tab's top page opens with, in one form: what the tab is for, a picture of how it moves, where it stands
 * now (done / not yet / next), and the way into the design page of its tier. A page does not name this file:
 * toc-sidebar.js, which every page reads, loads it on the top page of a tab.
 * What it shows:
 *   `<tab>/top.json`          written by the tab: {"what", "flow", "done", "open", "next", "numbers", "updated", "fold"}
 *                             (the form and its check: .claude/skills/explainer-pages/scripts/tab_top.py)
 *   `pages/_toc.json`         its `design`: the purpose written on the tier's design page, used when `what` is left out, so
 *                             that the sentence stands in one place (the page server lets a page read this list, not the
 *                             design page's own file)
 * With `fold` the head is one line that opens when pressed, for a tab whose top page is itself a screen looked at every day.
 * Nothing is written back. A tab with no top.json says so in the place of its state, so that a gap is seen.
 * Colours are the page's own --bg, --fg, --line, --link, --card and --muted.
 */
(function () {
  "use strict";

  var DESIGN_PAGE = "design/index.html";
  var LIST_FILE = "_toc.json";
  /** the three columns of the state: the key in top.json and the caption */
  var COLUMNS = [["done", "できた"], ["open", "まだ"], ["next", "次"]];
  /** the one line of a folded head */
  var FOLDED_CAPTION = "このタブの今と設計図";
  var NOT_WRITTEN = "まだ書かれていません";

  var CSS = [
    ".tt{--tt-fg:var(--fg,CanvasText);--tt-muted:var(--muted,color-mix(in srgb,var(--tt-fg) 65%,transparent));--tt-line:var(--line,color-mix(in srgb,var(--tt-fg) 22%,transparent));",
    "--tt-card:var(--card,color-mix(in srgb,var(--tt-fg) 4%,transparent));--tt-link:var(--link,LinkText);margin:12px 0 32px;font:15px/1.65 system-ui,sans-serif;color:var(--tt-fg);}",
    ".tt *{box-sizing:border-box;} .tt a{color:var(--tt-link);}",
    ".tt-what{margin:0 0 16px;font-size:16px;}",
    ".tt-cap{margin:0 0 6px;font-size:12.5px;font-weight:700;color:var(--tt-muted);}",
    ".tt-flow{display:flex;flex-wrap:wrap;align-items:stretch;gap:8px 0;margin:0 0 18px;padding:0;list-style:none;}",
    ".tt-flow li{display:flex;align-items:center;margin:0;flex:1 1 130px;min-width:130px;}",
    ".tt-box{flex:1;align-self:stretch;display:flex;flex-direction:column;justify-content:center;padding:10px 12px;border:1.5px solid var(--tt-link);border-radius:10px;background:var(--tt-card);text-align:center;}",
    "a.tt-box{text-decoration:none;color:inherit;} a.tt-box b{color:var(--tt-link);}",
    ".tt-box b{font-size:14.5px;} .tt-box small{display:block;font-size:12.5px;line-height:1.45;color:var(--tt-muted);}",
    ".tt-flow li+li::before{content:\"→\";flex:none;width:26px;text-align:center;color:var(--tt-muted);font-size:17px;}",
    ".tt-numbers{display:flex;flex-wrap:wrap;gap:10px;margin:0 0 18px;padding:0;list-style:none;}",
    ".tt-numbers li{flex:1 1 130px;margin:0;padding:8px 12px;border:1px solid var(--tt-line);border-radius:10px;background:var(--tt-card);}",
    ".tt-numbers b{display:block;font-size:21px;line-height:1.3;} .tt-numbers small{color:var(--tt-muted);font-size:12.5px;}",
    ".tt-now{display:grid;grid-template-columns:repeat(auto-fit,minmax(210px,1fr));gap:10px;margin:0 0 18px;}",
    ".tt-col{padding:10px 14px;border:1px solid var(--tt-line);border-radius:10px;background:var(--tt-card);}",
    ".tt-col ul{margin:0;padding-left:18px;} .tt-col li{margin:4px 0;} .tt-col p{margin:0;color:var(--tt-muted);}",
    ".tt-design{display:flex;align-items:baseline;gap:10px;padding:12px 16px;border:1.5px solid var(--tt-link);border-radius:10px;text-decoration:none;background:var(--tt-card);}",
    ".tt-design b{font-size:16px;flex:none;} .tt-design span{color:var(--tt-muted);font-size:13.5px;}",
    ".tt-date{float:right;font-weight:400;}",
    "details.tt{margin:8px 0 16px;} .tt summary{cursor:pointer;font-size:13.5px;color:var(--tt-muted);} .tt[open] summary{margin-bottom:12px;}",
    /* the list of pages below the head reads the same on every tab */
    "[data-toc-pages]{font:15px/1.65 system-ui,sans-serif;} [data-toc-pages] h2{font-size:18px;margin:28px 0 8px;padding-bottom:4px;border-bottom:1px solid var(--line,GrayText);}",
    "[data-toc-pages] h3{font-size:15.5px;margin:16px 0 4px;} [data-toc-pages] ul{margin:0;padding-left:20px;} [data-toc-pages] li{margin:4px 0;}",
    "[data-toc-new] p{font-size:13px;font-weight:700;margin:8px 0 2px;} [data-toc-new] small{margin-left:8px;color:var(--muted,GrayText);}",
    "[data-toc-new] ol{list-style:none;margin:0 0 8px;padding-left:20px;}"
  ].join("");

  function element(tag, className, content) {
    var node = document.createElement(tag);
    if (className) { node.className = className; }
    if (content !== undefined) { node.textContent = content; }
    return node;
  }

  /** The JSON at url, or null when it is not there or does not read. */
  function readJson(url) {
    return fetch(url, { cache: "no-cache" })
      .then(function (answer) { return answer.ok ? answer.json() : null; })
      .catch(function () { return null; });
  }

  /** One line of top.json: a string, or {"text", "href"} for a line that leads to a page. */
  function lineNode(line) {
    if (typeof line === "string") { return document.createTextNode(line); }
    var link = element("a", "", line.text);
    link.href = line.href;
    return link;
  }

  function flowList(flow) {
    var list = element("ol", "tt-flow");
    flow.forEach(function (step) {
      var box = element(step.href ? "a" : "div", "tt-box");
      if (step.href) { box.href = step.href; }
      box.appendChild(element("b", "", step.name));
      if (step.note) { box.appendChild(element("small", "", step.note)); }
      list.appendChild(element("li")).appendChild(box);
    });
    return list;
  }

  function numberList(numbers) {
    var list = element("ul", "tt-numbers");
    numbers.forEach(function (number) {
      var item = element("li");
      item.appendChild(element("b", "", number.value));
      item.appendChild(element("small", "", number.label));
      list.appendChild(item);
    });
    return list;
  }

  function stateColumns(top) {
    var row = element("div", "tt-now");
    COLUMNS.forEach(function (column) {
      var lines = top[column[0]] || [];
      var box = element("div", "tt-col");
      box.appendChild(element("div", "tt-cap", column[1]));
      if (!lines.length) { box.appendChild(element("p", "", NOT_WRITTEN)); }
      else {
        var list = element("ul");
        lines.forEach(function (line) { list.appendChild(element("li")).appendChild(lineNode(line)); });
        box.appendChild(list);
      }
      row.appendChild(box);
    });
    return row;
  }

  function designCard(url, design) {
    var card = element("a", "tt-design");
    card.href = url;
    card.appendChild(element("b", "", "設計図"));
    card.appendChild(element("span", "", "部品とつながり・データ・動く順・弱い所 (" + design.answer_count + " の問いに答えを書いた)"));
    return card;
  }

  function caption(words, date) {
    var node = element("div", "tt-cap", words);
    if (date) { node.appendChild(element("span", "tt-date", date + " の時点")); }
    return node;
  }

  function start() {
    var folder = new URL(".", location.href);
    Promise.all([readJson(new URL("top.json", folder)), readJson(new URL("../" + LIST_FILE, folder))]).then(function (read) {
      var top = read[0] || {};
      var design = read[1] && read[1].design;
      var style = element("style");
      style.textContent = CSS;
      document.head.appendChild(style);

      var head = element(top.fold ? "details" : "section", "tt");
      if (top.fold) { head.appendChild(element("summary", "", FOLDED_CAPTION)); }
      head.setAttribute("aria-label", "このタブの今");
      head.appendChild(element("p", "tt-what", top.what || (design && design.purpose) || "何をする所か: " + NOT_WRITTEN));
      if (top.flow && top.flow.length) {
        head.appendChild(caption("動き"));
        head.appendChild(flowList(top.flow));
      }
      if (top.numbers && top.numbers.length) { head.appendChild(numberList(top.numbers)); }
      head.appendChild(caption("今", top.updated));
      head.appendChild(stateColumns(top));
      if (design) { head.appendChild(designCard(new URL("../" + DESIGN_PAGE, folder).href, design)); }

      var root = document.querySelector("main") || document.body;
      var anchor = root.querySelector("p.sub") || root.querySelector("h1");
      if (anchor) { anchor.insertAdjacentElement("afterend", head); } else { root.insertBefore(head, root.firstChild); }
    });
  }

  start();
})();
