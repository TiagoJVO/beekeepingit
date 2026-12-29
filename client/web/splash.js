// The start-up screen of index.html (#1079): the browser's language, and gone
// with Flutter's first frame. A file of its own: the CSP refuses inline scripts.
(function () {
  "use strict";

  var languages = navigator.languages || [navigator.language || ""];
  var ours = languages.find(function (language) {
    return /^(en|pt)\b/i.test(language);
  });
  if (ours && /^pt/i.test(ours)) {
    document.documentElement.lang = "pt-PT";
    document.getElementById("splash-text").textContent = "A iniciar…";
    document
      .querySelector('meta[name="description"]')
      .setAttribute(
        "content",
        "Registe os seus apiários, atividades, jornadas e tarefas, mesmo sem rede.",
      );
  }

  window.addEventListener("flutter-first-frame", function () {
    document.getElementById("splash").remove();
  });
})();
