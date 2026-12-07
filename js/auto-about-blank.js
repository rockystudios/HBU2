(function () {
  // Phones and small touch devices should stay on the normal HBU page.
  // Do not auto-open, manually open, or reopen about:blank on mobile.
  const isPhone = Boolean(navigator.userAgentData?.mobile) ||
    /Android.*Mobile|iPhone|iPod|Windows Phone/i.test(navigator.userAgent) ||
    window.matchMedia("(max-width: 650px)").matches ||
    (window.matchMedia("(max-height: 500px) and (pointer: coarse)").matches);

  if (isPhone) {
    document.addEventListener("DOMContentLoaded", () => {
      document.querySelector(".settings-launch")?.remove();
    }, { once: true });
    return;
  }

  const key = "hbu-auto-about-blank-disabled";
  let enabled = true;
  let reopenOnClick = false;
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
      const reminder = doc.createElement("dialog");
      reminder.style.cssText = "width:min(390px,calc(100vw - 64px));padding:24px;border:1px solid #c084fc;border-radius:16px;background:#171021;color:#fff;font:16px system-ui,sans-serif;box-shadow:0 0 55px rgba(168,85,247,.35)";
      reminder.setAttribute("aria-labelledby", "close-old-tab-title");
      reminder.setAttribute("aria-describedby", "close-old-tab-message");
      const title = doc.createElement("h2");
      title.id = "close-old-tab-title";
      title.textContent = "Close the previous tab";
      const message = doc.createElement("p");
      message.id = "close-old-tab-message";
      message.textContent = "We recommend closing the previous HBU tab: the tab you opened this one from. Keep this about:blank tab open to use HBU.";
      const dismiss = doc.createElement("button");
      dismiss.type = "submit";
      dismiss.textContent = "OK";
      dismiss.style.cssText = "padding:8px 18px;border:0;border-radius:8px;background:#7e22ce;color:#fff;font:inherit;cursor:pointer";
      const form = doc.createElement("form");
      form.method = "dialog";
      form.append(dismiss);
      reminder.append(title, message, form);
      doc.body.append(reminder);
      frame.addEventListener("load", () => {
        if (tab.closed) return;
        if (window.top !== window) {
          reminder.showModal();
          return;
        }
        try {
          window.close();
        } catch (error) {
          console.warn("Could not close the original HBU tab.", error);
        }
        window.setTimeout(() => {
          if (!window.closed && !tab.closed) reminder.showModal();
        }, 300);
      }, { once: true });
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
    reopenOnClick = enabled && (result.opened || result.blocked) && window.top === window;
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
    const helpDialog = document.querySelector("#auto-blank-help-dialog");

    function updateSetting() {
      toggle.textContent = enabled ? "Disable auto open in about:blank" : "Enable auto open in about:blank";
      status.textContent = lastError || `Auto open is ${enabled ? "on" : "off"} in this browser.`;
    }
    function setEnabled(value) {
      try {
        if (value) localStorage.removeItem(key);
        else localStorage.setItem(key, "1");
        enabled = value;
        if (!enabled) reopenOnClick = false;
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
    document.querySelector("#auto-blank-settings-help").addEventListener("click", () => helpDialog.showModal());
    document.querySelector("#auto-blank-help-close").addEventListener("click", () => helpDialog.close());
    document.addEventListener("click", event => {
      if (!reopenOnClick || !enabled || !event.isTrusted) return;
      if (!document.querySelector("#chat-join")?.hidden) return;
      if (event.target?.closest?.("#about-blank-button, #auto-blank-toggle, #auto-blank-confirm, #auto-blank-settings-help, #auto-blank-help-dialog")) return;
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
        if (!enabled) reopenOnClick = false;
        lastError = "";
        updateSetting();
      }
    });
  });
})();
