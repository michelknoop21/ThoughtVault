import {
  blankBranding,
  validateBranding,
  validateLibrary,
  parseBranding,
  validateImage,
  validateAssets,
  MAX_FILE_BYTES,
  MAX_IMAGE_BYTES,
  sample,
} from "./branding.js";
import { renderDocument, paginate, fitDocument, bundled } from "./render.js";
const clone = (value) => JSON.parse(JSON.stringify(value));
const css = `
.tv-editor {container:tv-editor / inline-size;box-sizing:border-box;width:100%;height:min(820px,100dvh);display:flex;flex-direction:column;background:Canvas;color:CanvasText;font:14px system-ui}
.tv-editor * {box-sizing:border-box}
.tv-editor nav,.tv-editor footer {display:flex;align-items:center;gap:8px;padding:10px 16px}
.tv-editor nav h2 {margin:0 auto 0 0;font-size:18px}
.tv-editor nav select {max-width:48%}
.tv-editor button,.tv-editor select,.tv-editor input,.tv-editor textarea {font:inherit;color:inherit;background:Canvas;border:1px solid #8888;border-radius:6px;padding:6px 9px;min-height:34px}
.tv-editor button,.tv-editor summary {cursor:pointer}
.tv-editor :focus-visible {outline:3px solid #9966ed;outline-offset:2px}
.tv-editor .layout {display:flex;flex:1;min-height:0;border-block:1px solid #8885}
.tv-editor .preview {min-width:0;flex:1;background:#7772;padding:14px}
.tv-editor iframe {border:0;width:100%;height:100%;background:white}
.tv-editor .fields {width:39%;overflow:auto;padding:6px 16px}
.tv-editor details {border-bottom:1px solid #8885;padding-bottom:4px}
.tv-editor summary {padding:12px 0;font-weight:600}
.tv-editor label {display:flex;flex-direction:column;gap:4px;margin:6px 0 12px}
.tv-editor .check {flex-direction:row;align-items:center}
.tv-editor input[type=color],.tv-editor input[type=file] {width:100%}
.tv-editor .asset img {max-width:150px;max-height:60px;object-fit:contain}
.tv-editor dialog {color:inherit;background:Canvas;border:1px solid #8888;border-radius:10px;padding:16px;max-height:90%;overflow:auto}
.tv-editor dialog button {display:block;width:100%;margin:4px 0;text-align:start}
.tv-editor footer small {margin-right:auto}
.tv-editor .primary {background:#7041b3;color:white}
.tv-editor .status {margin:0;padding-inline:16px}
.tv-editor .mobile-toggle,.tv-editor [hidden] {display:none!important}
@container tv-editor (max-width:700px) {
  .tv-editor .mobile-toggle {display:flex!important}
  .tv-editor[data-pane=edit] .preview,.tv-editor[data-pane=preview] .fields {display:none}
  .tv-editor .fields {width:100%}
}
`;
export function mountEditor(
  root,
  {
    library = { schemaVersion: 1, defaultId: null, styles: [] },
    onSave,
    onExport,
  } = {},
) {
  let saved = validateLibrary(library),
    selected = saved.styles[0]?.id || "",
    draft = null,
    busy = false,
    previewGeneration = 0;
  root.className = "tv-editor";
  root.dataset.pane = "edit";
  const sheet = document.createElement("style");
  sheet.textContent = css;
  root.append(sheet);
  const heading = document.createElement("h2");
  heading.textContent = "Huisstijlen";
  const nav = document.createElement("nav");
  nav.setAttribute("aria-label", "Huisstijlen beheren");
  root.append(nav);
  nav.append(heading);
  const picker = document.createElement("select");
  picker.setAttribute("aria-label", "Huisstijl kiezen");
  nav.append(picker);
  const status = document.createElement("p");
  status.className = "status";
  status.setAttribute("role", "status");
  root.append(status);
  const panes = document.createElement("nav");
  panes.className = "mobile-toggle";
  root.append(panes);
  for (const [text, value] of [
    ["Instellingen", "edit"],
    ["Voorbeeld", "preview"],
  ]) {
    const tab = button(panes, text, () => {
      root.dataset.pane = value;
      for (const button of panes.children)
        button.setAttribute("aria-pressed", String(button === tab));
    });
    tab.setAttribute("aria-pressed", String(value === "edit"));
  }
  const layout = document.createElement("div");
  layout.className = "layout";
  root.append(layout);
  const fields = document.createElement("div");
  fields.className = "fields";
  layout.append(fields);
  const preview = document.createElement("div");
  preview.className = "preview";
  layout.prepend(preview);
  const frame = document.createElement("iframe");
  frame.title = "Voorbeeldnotule in deze huisstijl";
  frame.setAttribute("sandbox", "allow-same-origin");
  preview.append(frame);
  function button(parent, text, action) {
    const b = document.createElement("button");
    b.type = "button";
    b.textContent = text;
    b.onclick = () => perform(action, b);
    parent.append(b);
    return b;
  }
  async function perform(action, trigger) {
    if (busy) return;
    status.textContent = "";
    try {
      await action();
    } catch (e) {
      status.textContent = e.message || String(e);
    } finally {
      if (trigger && document.activeElement === document.body) {
        const replacement = [...root.querySelectorAll("button")].find(
          (button) => button.textContent === trigger.textContent,
        );
        (replacement || picker).focus();
      }
    }
  }
  async function persist(next) {
    busy = true;
    root.querySelectorAll("button").forEach((b) => (b.disabled = true));
    try {
      next = validateLibrary(next);
      for (const b of next.styles) await validateAssets(b);
      if (onSave) await onSave(next);
      else if (window.webkit?.messageHandlers?.branding) await nativeSave(next);
      saved = clone(next);
      status.textContent = "Opgeslagen";
    } finally {
      busy = false;
      root.querySelectorAll("button").forEach((b) => (b.disabled = false));
    }
  }
  let nativeResult;
  function nativeSave(value) {
    return new Promise((resolve, reject) => {
      nativeResult = { resolve, reject };
      window.webkit.messageHandlers.branding.postMessage({
        type: "save",
        library: value,
      });
    });
  }
  const menu = document.createElement("dialog");
  menu.setAttribute("aria-label", "Huisstijlen beheren");
  root.append(menu);
  button(nav, "Beheren", () => menu.showModal());
  menu.addEventListener("click", event => {
    if (menu.open && event.target.closest("button")) menu.close();
  });
  const footer = document.createElement("footer");
  const hint = document.createElement("small");
  hint.textContent = "Eerdere notulen behouden hun huisstijl.";
  footer.append(hint);
  root.append(footer);
  let activeGroup = "Bedrijf";
  let lastSavedSelection = selected;
  button(menu, "Nieuwe huisstijl", () => {
    draft = { ...blankBranding(), id: crypto.randomUUID() };
    selected = draft.id;
    draw();
  });
  button(menu, "Yinga toevoegen", async () => {
    const current = saved.styles.find((b) => b.id === "yinga");
    if (current) {
      selected = current.id;
      draft = clone(current);
      draw();
      return;
    }
    const b = clone(bundled.yinga);
    await persist({ ...saved, styles: [...saved.styles, b] });
    selected = b.id;
    draft = b;
    draw();
  });
  button(menu, "Importeren", () => input.click());
  const input = document.createElement("input");
  input.type = "file";
  input.accept = ".tvhuisstijl,application/json";
  input.hidden = true;
  nav.append(input);
  input.onchange = () =>
    perform(async () => {
      const file = input.files[0];
      if (!file) return;
      if (file.size > MAX_FILE_BYTES)
        throw Error("Het bestand is groter dan 12 MB.");
      let b = parseBranding(await file.text());
      if (b.id === "thoughtvault") b = { ...b, id: crypto.randomUUID() };
      const existing = saved.styles.find((style) => style.id === b.id);
      if (
        existing &&
        !confirm(
          "Deze huisstijl bestaat al. Vervangen door de geïmporteerde versie? Eerdere notulen blijven ongewijzigd.",
        )
      )
        return;
      const imported = existing
        ? { ...b, revision: Math.max(existing.revision, b.revision) + 1 }
        : b;
      await persist({
        ...saved,
        styles: [
          ...saved.styles.filter((style) => style.id !== b.id),
          imported,
        ],
      });
      selected = imported.id;
      draft = imported;
      draw();
      input.value = "";
    });
  const actions = document.createElement("div");
  menu.append(actions);
  button(menu, "Sluiten", () => menu.close());
  picker.onchange = () => {
    selected = picker.value;
    draft = clone(saved.styles.find((b) => b.id === selected));
    draw();
  };
  function field(
    parent,
    label,
    key,
    { type = "text", min, max, options } = {},
  ) {
    const l = document.createElement("label");
    l.textContent = label;
    parent.append(l);
    const el = document.createElement(
      options
        ? "select"
        : [
              "contact",
              "header",
              "footer",
              "coverHeader",
              "coverFooter",
            ].includes(key)
          ? "textarea"
          : "input",
    );
    if (options)
      for (const [value, text] of options) {
        const option = document.createElement("option");
        option.value = value;
        option.textContent = text;
        el.append(option);
      }
    else if (el.tagName === "INPUT") el.type = type;
    if (min !== undefined) {
      el.min = min;
      el.max = max;
      el.step = key === "fontSize" ? 0.5 : 0.1;
    }
    if (type === "checkbox") {
      l.className = "check";
      el.checked = draft[key];
    } else el.value = draft[key];
    el.setAttribute("aria-label", label);
    l.append(el);
    el.oninput = () => {
      draft[key] =
        type === "checkbox"
          ? el.checked
          : type === "number"
            ? Number(el.value)
            : el.value;
      updatePreview();
    };
  }
  function group(title) {
    const f = document.createElement("details");
    const legend = document.createElement("summary");
    legend.textContent = title;
    f.name = "huisstijlinstellingen";
    f.open = title === activeGroup;
    f.append(legend);
    fields.append(f);
    return f;
  }
  function asset(parent, label, key) {
    const l = document.createElement("label");
    l.className = "asset";
    l.textContent = label + " (PNG/JPEG, maximaal 2 MB)";
    parent.append(l);
    if (draft[key]) {
      const img = document.createElement("img");
      img.src = draft[key];
      img.alt = label;
      l.append(img);
    }
    const el = document.createElement("input");
    el.type = "file";
    el.accept = "image/png,image/jpeg";
    el.setAttribute("aria-label", label);
    l.append(el);
    el.onchange = () =>
      perform(async () => {
        const file = el.files[0];
        if (!file) return;
        if (file.size > MAX_IMAGE_BYTES)
          throw Error("De afbeelding is groter dan 2 MB.");
        const uri = await new Promise((resolve, reject) => {
          const reader = new FileReader();
          reader.onload = () => resolve(reader.result);
          reader.onerror = reject;
          reader.readAsDataURL(file);
        });
        validateImage(uri);
        const image = new Image();
        image.src = uri;
        await image.decode();
        if (
          image.naturalWidth > 10000 ||
          image.naturalHeight > 10000 ||
          image.naturalWidth * image.naturalHeight > 25000000
        )
          throw Error(
            "De afbeelding heeft te veel pixels. Gebruik maximaal 25 megapixels.",
          );
        draft[key] = uri;
        draw();
      });
    if (draft[key])
      button(parent, label + " verwijderen", () => {
        draft[key] = "";
        draw();
      });
  }
  async function updatePreview() {
    if (!frame.clientWidth) return;
    const generation = ++previewGeneration;
    try {
      const html = renderDocument({ ...sample, branding: draft });
      frame.onload = async () => {
        if (generation !== previewGeneration) return;
        try {
          await paginate(frame.contentDocument);
          fitDocument(frame.contentDocument);
        } catch (error) {
          if (generation === previewGeneration) status.textContent = error.message;
        }
      };
      frame.srcdoc = html;
    } catch (e) {
      status.textContent = e.message;
    }
  }
  function draw() {
    if (fields.querySelector("details")) {
      activeGroup = fields.querySelector("details[open] > summary")?.textContent;
    }
    if (saved.styles.some(style => style.id === selected)) lastSavedSelection = selected;
    picker.replaceChildren();
    for (const b of saved.styles) {
      const option = document.createElement("option");
      option.value = b.id;
      option.textContent =
        b.name + (b.id === saved.defaultId ? " (standaard)" : "");
      picker.append(option);
    }
    if (draft && !saved.styles.some((b) => b.id === draft.id)) {
      const option = document.createElement("option");
      option.value = draft.id;
      option.textContent = draft.name + " (nog niet opgeslagen)";
      picker.append(option);
    }
    picker.value = selected;
    fields.replaceChildren();
    actions.replaceChildren();
    footer.replaceChildren(hint);
    if (!draft) {
      const empty = document.createElement("p");
      empty.textContent =
        "Voeg de kant-en-klare Yinga-huisstijl toe of maak je eigen huisstijl.";
      fields.append(empty);
      updatePreview();
      return;
    }
    const details = group("Bedrijf");
    field(details, "Naam huisstijl", "name");
    field(details, "Bedrijfsnaam", "company");
    field(details, "Contactgegevens", "contact");
    const design = group("Opmaak");
    field(design, "Indeling", "layout", {
      options: [
        ["compact", "Compact"],
        ["cover", "Met voorblad"],
      ],
    });
    for (const [key, label] of [
      ["textColor", "Tekstkleur"],
      ["headingColor", "Kopkleur"],
      ["accentColor", "Accentkleur"],
    ])
      field(design, label, key, { type: "color" });
    for (const [key, label] of [
      ["bodyFont", "Lettertype tekst"],
      ["headingFont", "Lettertype koppen"],
    ])
      field(design, label, key, {
        options: [
          ["Carlito", "Carlito"],
          ["Caladea", "Caladea"],
        ],
      });
    field(design, "Lettergrootte (pt)", "fontSize", {
      type: "number",
      min: 9,
      max: 20,
    });
    field(design, "Regelafstand", "lineHeight", {
      type: "number",
      min: 1,
      max: 2.5,
    });
    const margins = group("Paginamarges");
    for (const [key, label] of [
      ["marginTop", "Boven"],
      ["marginBottom", "Onder"],
      ["marginLeft", "Links"],
      ["marginRight", "Rechts"],
    ])
      field(margins, label + " (mm)", key, {
        type: "number",
        min: key === "marginLeft" || key === "marginRight" ? 10 : 15,
        max: 40,
      });
    const cover = group("Voorblad");
    field(cover, "Koptekst voorblad", "coverHeader");
    field(cover, "Voettekst voorblad", "coverFooter");
    asset(cover, "Voorbladbanner", "coverBanner");
    const recurring = group("Terugkerende kop en voet");
    asset(recurring, "Logo", "logo");
    asset(recurring, "Kopbanner", "headerBanner");
    asset(recurring, "Voetbanner", "footerBanner");
    field(recurring, "Koptekst", "header");
    field(recurring, "Voettekst", "footer");
    for (const [key, label] of [
      ["runningHeader", "Koptekst op iedere inhoudspagina"],
      ["runningFooter", "Voettekst op iedere inhoudspagina"],
      ["pageNumbers", "Paginanummers"],
    ])
      field(recurring, label, key, { type: "checkbox" });
    button(footer, "Annuleren", () => {
      const previous = saved.styles.find(b => b.id === lastSavedSelection) || saved.styles[0];
      draft = previous ? clone(previous) : null;
      selected = previous?.id || "";
      draw();
    });
    button(footer, "Opslaan", async () => {
      const previous = saved.styles.find((b) => b.id === draft.id);
      const b = validateBranding({
        ...draft,
        revision: (previous?.revision || 0) + 1,
      });
      await persist({
        ...saved,
        styles: [...saved.styles.filter((s) => s.id !== b.id), b],
      });
      draft = clone(b);
      draw();
    }).className = "primary";
    button(actions, "Dupliceren", () => {
      draft = {
        ...clone(draft),
        id: crypto.randomUUID(),
        revision: 1,
        name: draft.name + " (kopie)",
      };
      selected = draft.id;
      draw();
    });
    button(actions, "Standaard maken", async () => {
      if (!saved.styles.some((b) => b.id === draft.id))
        throw Error("Sla de huisstijl eerst op.");
      await persist({ ...saved, defaultId: draft.id });
      draw();
    });
    button(actions, "Standaard ThoughtVault", async () => {
      await persist({ ...saved, defaultId: null });
      draw();
    });
    button(actions, "Exporteren", async () => {
      const b = validateBranding(draft);
      const payload = {
        name: b.name + ".tvhuisstijl",
        text: JSON.stringify(b, null, 2),
      };
      if (onExport) await onExport(payload);
      else if (window.webkit?.messageHandlers?.branding)
        window.webkit.messageHandlers.branding.postMessage({
          type: "export",
          ...payload,
        });
      else {
        const a = document.createElement("a");
        a.href = URL.createObjectURL(
          new Blob([payload.text], { type: "application/json" }),
        );
        a.download = payload.name;
        a.click();
        setTimeout(() => URL.revokeObjectURL(a.href), 1000);
      }
    });
    button(actions, "Verwijderen", async () => {
      if (
        !confirm("Huisstijl verwijderen? Eerdere notulen behouden hun versie.")
      )
        return;
      await persist({
        ...saved,
        defaultId: saved.defaultId === draft.id ? null : saved.defaultId,
        styles: saved.styles.filter((s) => s.id !== draft.id),
      });
      selected = saved.styles[0]?.id || "";
      draft = selected ? clone(saved.styles[0]) : null;
      draw();
    });
    updatePreview();
  }
  if (selected) draft = clone(saved.styles[0]);
  draw();
  const resize = new ResizeObserver(() => {
    updatePreview();
  });
  resize.observe(preview);
  return {
    loadLibrary(value) {
      saved = validateLibrary(value);
      selected = saved.styles[0]?.id || "";
      draft = selected ? clone(saved.styles[0]) : null;
      draw();
    },
    saved(error) {
      if (error) nativeResult?.reject(Error(error));
      else nativeResult?.resolve();
      nativeResult = null;
    },
    destroy() {
      resize.disconnect();
      root.replaceChildren();
    },
  };
}
