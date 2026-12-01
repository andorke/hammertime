(() => {
  const STORAGE_KEY = "hammertime-theme";
  const root = document.documentElement;

  const setTheme = (theme) => {
    root.setAttribute("data-theme", theme);
    try {
      localStorage.setItem(STORAGE_KEY, theme);
    } catch (_) {}
  };

  const themeBtn = document.getElementById("theme-toggle");
  if (themeBtn) {
    themeBtn.addEventListener("click", () => {
      const current = root.getAttribute("data-theme") === "light" ? "light" : "dark";
      setTheme(current === "dark" ? "light" : "dark");
    });
  }

  document.querySelectorAll("[data-copy-target]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const targetId = btn.getAttribute("data-copy-target");
      const target = targetId ? document.getElementById(targetId) : null;
      if (!target) return;

      const text = target.textContent.trim();
      const defaultLabel = btn.getAttribute("data-label") || btn.textContent.trim();
      const copiedLabel = btn.getAttribute("data-copied-label") || "Copied";

      try {
        await navigator.clipboard.writeText(text);
        btn.textContent = copiedLabel;
        btn.classList.add("copied");
        window.setTimeout(() => {
          btn.textContent = defaultLabel;
          btn.classList.remove("copied");
        }, 1600);
      } catch (_) {}
    });
  });
})();
