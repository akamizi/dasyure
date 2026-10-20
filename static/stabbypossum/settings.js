(() => {
  "use strict";

  // The admin shell is one page per subject now, and most of them carry
  // no settings form at all -- Moderation is buttons only.  Returning
  // here when the form is missing left every handler below unattached
  // on those pages: the Nuke and Unnuke buttons did nothing at all when
  // clicked, with no error anywhere.
  const form = document.getElementById("xeno-settings-form");
  const result = (form && form.querySelector(".xeno-settings-result"))
    || document.querySelector(".xeno-settings-result");
  const submit = form && form.querySelector("[type=submit]");

  // Somewhere to put an error on a page that has no result box.
  function report(message) {
    if (result) {
      result.textContent = message;
      result.classList.add("negative");
      result.hidden = false;
      return;
    }
    window.alert(message);
  }

  document.querySelectorAll(".xeno-unnuke").forEach(button => {
    button.addEventListener("click", async () => {
      const instance = button.dataset.instance || "";
      if (!instance || !window.confirm(`Unnuke ${instance}?`)) return;

      button.disabled = true;
      button.classList.add("loading");
      try {
        const authority = instance.includes(":") && !instance.startsWith("[")
          ? `[${instance}]`
          : instance;
        const response = await fetch("/api/v1/stabbypossum/nuke", {
          method: "POST",
          headers: {
            Accept: "application/json",
            "Content-Type": "application/json",
            "X-Instance-UI": "1"
          },
          credentials: "same-origin",
          body: JSON.stringify({ actor: `https://${authority}/`, nuked: false })
        });
        if (!response.ok) {
          throw new Error(`Unnuke failed (${response.status})`);
        }
        window.location.reload();
      } catch (error) {
        report(error.message || String(error));
        button.disabled = false;
        button.classList.remove("loading");
      }
    });
  });

  async function opaqueAction(button, action) {
    const host = button.dataset.host || "";
    if (!host) return;
    if (action === "nuke" && !window.confirm(`Nuke ${host}?`)) return;

    button.disabled = true;
    button.classList.add("loading");
    try {
      const endpoint = action === "nuke"
        ? "/api/v1/stabbypossum/nuke"
        : "/api/v1/stabbypossum/instance-policy/pass";
      const body = action === "nuke"
        ? { actor: `https://${host}/`, nuked: true }
        : { host };
      const response = await fetch(endpoint, {
        method: "POST",
        headers: {
          Accept: "application/json",
          "Content-Type": "application/json",
          "X-Instance-UI": "1"
        },
        credentials: "same-origin",
        body: JSON.stringify(body)
      });
      if (!response.ok) {
        throw new Error(`${action === "nuke" ? "Nuke" : "Pass"} failed (${response.status})`);
      }
      window.location.reload();
    } catch (error) {
      report(error.message || String(error));
      button.disabled = false;
      button.classList.remove("loading");
    }
  }

  document.querySelectorAll(".xeno-opaque-pass").forEach(button => {
    button.addEventListener("click", () => opaqueAction(button, "pass"));
  });

  document.querySelectorAll(".xeno-opaque-nuke").forEach(button => {
    button.addEventListener("click", () => opaqueAction(button, "nuke"));
  });

  async function deadInstanceAction(button, host, dead) {
    if (!host) return;
    if (dead && !window.confirm(`Declare ${host} dead?`)) return;

    button.disabled = true;
    button.classList.add("loading");
    try {
      const response = await fetch("/api/v1/stabbypossum/dead-instance", {
        method: "POST",
        headers: {
          Accept: "application/json",
          "Content-Type": "application/json",
          "X-Instance-UI": "1"
        },
        credentials: "same-origin",
        body: JSON.stringify({ host, dead })
      });
      if (!response.ok) {
        throw new Error(`${dead ? "Declare dead" : "Resurrect"} failed (${response.status})`);
      }
      window.location.reload();
    } catch (error) {
      report(error.message || String(error));
      button.disabled = false;
      button.classList.remove("loading");
    }
  }

  document.querySelectorAll(".xeno-dead-resurrect").forEach(button => {
    button.addEventListener("click", () =>
      deadInstanceAction(button, button.dataset.host || "", false));
  });

  document.querySelectorAll(".xeno-dead-declare").forEach(button => {
    button.addEventListener("click", () => {
      const field = button.parentElement.querySelector(".xeno-dead-declare-host");
      deadInstanceAction(button, (field ? field.value : "").trim(), true);
    });
  });

  const aliasInput = document.getElementById("xeno-alias-input");
  const aliasResult = form.querySelector(".xeno-alias-result");

  function showAliasResult(message, positive) {
    if (!aliasResult) return;
    aliasResult.textContent = message;
    aliasResult.classList.toggle("positive", positive);
    aliasResult.classList.toggle("negative", !positive);
    aliasResult.hidden = false;
  }

  async function changeAlias(endpoint, alias, button) {
    button.disabled = true;
    button.classList.add("loading");
    try {
      const response = await fetch(endpoint, {
        method: "POST",
        headers: {
          Accept: "application/json",
          "Content-Type": "application/json",
          "X-Instance-UI": "1"
        },
        credentials: "same-origin",
        body: JSON.stringify({ alias })
      });
      const payload = await response.json().catch(() => ({}));
      if (!response.ok) {
        throw new Error(payload.error || `Alias update failed (${response.status})`);
      }
      showAliasResult("Alias updated", true);
      window.setTimeout(() => window.location.reload(), 250);
    } catch (error) {
      showAliasResult(error.message || String(error), false);
      button.disabled = false;
      button.classList.remove("loading");
    }
  }

  form.querySelector(".xeno-alias-add")?.addEventListener("click", event => {
    const alias = aliasInput?.value.trim() || "";
    if (!alias) {
      showAliasResult("Enter an account alias", false);
      return;
    }
    changeAlias(
      "/api/v1/stabbypossum/webfinger-aliases/create",
      alias,
      event.currentTarget
    );
  });

  form.querySelectorAll(".xeno-alias-remove").forEach(button => {
    button.addEventListener("click", () => {
      const alias = button.dataset.alias || "";
      if (!alias || !window.confirm(`Remove @${alias}?`)) return;
      changeAlias(
        "/api/v1/stabbypossum/webfinger-aliases/delete",
        alias,
        button
      );
    });
  });






  //  One address, and it is the form's own.  This used to choose
  //  between two API endpoints on a data-advanced flag, sending the
  //  whole form to the settings API for half the fields -- and that
  //  API means "everything present is everything", which was true
  //  while one form carried every field and became false the moment
  //  it was split into pages.  Posting where the form says posts to
  //  the panel, and the panel is what tells the server which fields
  //  this page owns.
  //  Pages that carry no form -- Moderation is one -- skip this and
  //  keep the button handlers above.
  if (!form) return;

  form.addEventListener("submit", async event => {
    event.preventDefault();
    submit.disabled = true;
    submit.classList.add("loading");
    result.hidden = true;
    result.classList.remove("positive", "negative");

    try {
      const saved = await fetch(form.action, {
        method: "POST",
        headers: { "X-Instance-UI": "1" },
        credentials: "same-origin",
        body: new FormData(form)
      });
      if (!saved.ok) {
        //  The server says what it refused; show that, not a number.
        const reason = (await saved.text()).trim();
        throw new Error(reason || `Save failed (${saved.status})`);
      }

      result.textContent = "Settings updated";
      result.classList.add("positive");
      result.hidden = false;
      window.setTimeout(() => window.location.reload(), 500);
    } catch (error) {
      result.textContent = error.message || String(error);
      result.classList.add("negative");
      result.hidden = false;
    } finally {
      submit.disabled = false;
      submit.classList.remove("loading");
    }
  });
})();
