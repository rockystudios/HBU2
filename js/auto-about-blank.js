(function () {
  const key = "hbu-auto-about-blank-disabled";
  let enabled = true;
  let retryBlockedPopup = false;
  let lastError = "";
  try {
    enabled = localStorage.getItem(key) !== "1";
  } catch (error) {
    console.warn("Could not read the about:blank preference.", error);
    lastError = "Your browser could not read the about:blank preference.";
  }

  function openAboutBlank() {
    let tab;
    try {
      tab = window.open("about:blank", "_blank");
      if (!tab) return { opened: false, blocked: true, error: "Pop-up blocked. Allow pop-ups for HBU in your browser settings." };
      const doc = tab.document;
      doc.title = "Clever";
      const sourceIcon = document.querySelector('link[rel="icon"]');
      if (sourceIcon) {
        const icon = doc.createElement("link");
        icon.rel = "icon";
        icon.href = sourceIcon.href;
        doc.head.append(icon);
      }
      doc.documentElement.style.height = "100%";
      doc.body.style.cssText = "margin:0;height:100%;overflow:hidden";
      const frame = doc.createElement("iframe");
      frame.title = "Clever";
      frame.style.cssText = "display:block;width:100%;height:100%;border:0";
      frame.allow = "autoplay; fullscreen; gamepad; clipboard-read; clipboard-write";
      frame.allowFullscreen = true;
      if (window.top === window) {
        frame.addEventListener("load", () => {
          try {
            if (!tab.closed) window.close();
          } catch (error) {
            console.warn("Could not close the original HBU tab.", error);
          }
        }, { once: true });
      }
      frame.src = window.location.href;
      doc.body.append(frame);
      tab.opener = null;
      try {
        tab.focus();
      } catch (error) {
        console.warn("Could not focus the new HBU tab.", error);
      }
      return { opened: true, blocked: false, error: "" };
    } catch (error) {
      if (tab) tab.close();
      console.error("Could not open HBU in about:blank.", error);
      return { opened: false, blocked: false, error: "Could not open about:blank. Please try again." };
    }
  }

  function attemptOpen() {
    const result = openAboutBlank();
    retryBlockedPopup = enabled && result.blocked && window.top === window;
    if (result.error) {
      lastError = result.error;
      console.warn(result.error);
    } else {
      lastError = "";
    }
    return result;
  }

  // The new tab embeds HBU; never open another tab from inside an iframe.
  if (enabled && window.top === window) {
    attemptOpen();
  }

  document.addEventListener("DOMContentLoaded", () => {
    const toggle = document.querySelector("#auto-blank-toggle");
    const status = document.querySelector("#auto-blank-status");
    const dialog = document.querySelector("#auto-blank-confirm");

    function updateSetting() {
      toggle.textContent = enabled ? "Disable auto open in about:blank" : "Enable auto open in about:blank";
      status.textContent = lastError || `Auto open is ${enabled ? "on" : "off"} in this browser.`;
    }
    function setEnabled(value) {
      try {
        if (value) localStorage.removeItem(key);
        else localStorage.setItem(key, "1");
        enabled = value;
        if (!enabled) retryBlockedPopup = false;
        lastError = "";
        updateSetting();
      } catch (error) {
        console.error("Could not save the about:blank preference.", error);
        status.textContent = "Could not save this setting. Check browser storage and try again.";
      }
    }
    function openManually() {
      attemptOpen();
      updateSetting();
    }

    updateSetting();
    document.querySelector("#about-blank-button").addEventListener("click", openManually);
    document.addEventListener("click", event => {
      if (!retryBlockedPopup || !enabled || !event.isTrusted) return;
      if (event.target?.closest?.("#about-blank-button, #auto-blank-toggle, #auto-blank-confirm")) return;
      attemptOpen();
      updateSetting();
    });
    toggle.addEventListener("click", () => {
      if (enabled) dialog.showModal();
      else setEnabled(true);
    });
    document.querySelector("#auto-blank-no").addEventListener("click", () => dialog.close());
    document.querySelector("#auto-blank-yes").addEventListener("click", () => {
      setEnabled(false);
      dialog.close();
    });
    window.addEventListener("storage", event => {
      if (event.key === key || event.key === null) {
        enabled = event.key === null || event.newValue !== "1";
        if (!enabled) retryBlockedPopup = false;
        lastError = "";
        updateSetting();
      }
    });
  });
})();
