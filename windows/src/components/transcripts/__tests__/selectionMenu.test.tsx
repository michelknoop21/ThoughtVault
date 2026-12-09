import { act } from "react";
import { createRoot } from "react-dom/client";
import { describe, expect, it, vi } from "vitest";
import { SelectionMenuItems, beginSelection, selectionHint, toggleSelection, type BulkSelection } from "../selectionMenu";

const off: BulkSelection = { mode: false, selected: new Set() };

describe("selection helpers", () => {
  it("says what merging still needs", () => {
    expect(selectionHint(0)).toBe("Kies minstens twee notulen om samen te voegen.");
    expect(selectionHint(1)).toBe("1 gekozen. Kies nog minstens één notule om samen te voegen.");
    expect(selectionHint(3)).toBe("3 gekozen.");
  });

  it("starts fresh from a card, keeps earlier picks once selecting", () => {
    expect([...beginSelection({ mode: false, selected: new Set(["stale"]) }, "a").selected]).toEqual(["a"]);
    const on = beginSelection(beginSelection(off, "a"), "b");
    expect(on.mode).toBe(true);
    expect([...on.selected].sort()).toEqual(["a", "b"]);
    expect([...toggleSelection(on, "a").selected]).toEqual(["b"]);
  });
});

describe("SelectionMenuItems", () => {
  async function render(bulk: BulkSelection, id = "a") {
    const container = document.createElement("div");
    const root = createRoot(container);
    const onChange = vi.fn(), onMerge = vi.fn(), onClose = vi.fn();
    await act(async () => root.render(<SelectionMenuItems id={id} bulk={bulk} merging={false} onChange={onChange} onMerge={onMerge} onClose={onClose} />));
    const click = async (text: string) => act(async () => [...container.querySelectorAll("button")].find(b => b.textContent?.trim().startsWith(text))!.click());
    return { container, onChange, onMerge, onClose, click, unmount: () => act(async () => root.unmount()) };
  }

  it("'Samenvoegen met…' starts the selection with this card checked", async () => {
    const view = await render(off);
    expect(view.container.textContent).toContain("Selecteren");
    await view.click("Samenvoegen met");
    expect(view.onChange).toHaveBeenCalledWith({ mode: true, selected: new Set(["a"]) });
    expect(view.onClose).toHaveBeenCalled();
    await view.unmount();
  });

  it("opens the merge for the chosen notes once two are picked", async () => {
    const view = await render({ mode: true, selected: new Set(["a", "b"]) }, "c");
    expect(view.container.textContent).toContain("Aanvinken");
    await view.click("Samenvoegen (2)");
    expect(view.onMerge).toHaveBeenCalledWith(["a", "b"]);
    await view.unmount();
  });
});
