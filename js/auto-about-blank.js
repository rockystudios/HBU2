(function () {
  // Keep the normal HBU page on every device. Opening a blank tab is manual only.
  const isPhone = Boolean(navigator.userAgentData?.mobile) ||
    /Android.*Mobile|iPhone|iPod|Windows Phone/i.test(navigator.userAgent) ||
    window.matchMedia("(max-width: 650px)").matches ||
    window.matchMedia("(max-height: 500px) and (pointer: coarse)").matches;

  document.addEventListener("DOMContentLoaded", () => {
    const launchArea = document.querySelector(".settings-launch");
    const openButton = document.querySelector("#about-blank-button");
    const status = document.querySelector("#auto-blank-status");
    const helpButton = document.querySelector("#auto-blank-settings-help");
    const helpDialog = document.querySelector("#auto-blank-help-dialog");
    const helpClose = document.querySelector("#auto-blank-help-close");

    if (isPhone) {
      launchArea?.remove();
      return;
    }

    if (!openButton || !status) return;

    openButton.addEventListener("click", () => {
      // This is the only place a blank tab can be opened: a deliberate button click.
      const tab = window.open("about:blank", "_blank");
      if (!tab) {
        status.textContent = "Pop-up blocked. Allow pop-ups for HBU, then try again.";
        return;
      }

      try {
        tab.opener = null;
        tab.document.title = "Blank tab";
      } catch (error) {
        console.warn("The blank tab opened, but its title could not be set.", error);
      }
      status.textContent = "A blank tab was opened. Your HBU page remains open here.";
    });

    if (helpButton && helpDialog) {
      helpButton.addEventListener("click", () => helpDialog.showModal());
    }
    if (helpClose && helpDialog) {
      helpClose.addEventListener("click", () => helpDialog.close());
    }
  });
})();
