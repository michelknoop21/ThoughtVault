import { CheckboxChecked24Regular, CheckboxUnchecked24Regular, Copy24Regular } from "../ui/StudioIcons";

/** Multi-select on the Notulen list: whether it is on and which notes are chosen. */
export interface BulkSelection {
  mode: boolean;
  selected: Set<string>;
}

/** The line above the list while selecting: the count and what merging still needs. */
export function selectionHint(count: number): string {
  if (count === 0) return "Kies minstens twee notulen om samen te voegen.";
  if (count === 1) return "1 gekozen. Kies nog minstens één notule om samen te voegen.";
  return `${count} gekozen.`;
}

/** Turns selection on with this note checked; keeps earlier picks when it was already on. */
export function beginSelection(bulk: BulkSelection, id: string): BulkSelection {
  const selected = bulk.mode ? new Set(bulk.selected) : new Set<string>();
  selected.add(id);
  return { mode: true, selected };
}

export function toggleSelection(bulk: BulkSelection, id: string): BulkSelection {
  const selected = new Set(bulk.selected);
  if (selected.has(id)) selected.delete(id); else selected.add(id);
  return { mode: bulk.mode, selected };
}

interface SelectionMenuItemsProps {
  id: string;
  bulk: BulkSelection;
  merging: boolean;
  onChange: (bulk: BulkSelection) => void;
  onMerge: (ids: string[]) => void;
  onClose: () => void;
}

/** Context menu entries that start the selection or merge it, as on macOS and iOS. */
export function SelectionMenuItems({ id, bulk, merging, onChange, onMerge, onClose }: SelectionMenuItemsProps) {
  const run = (action: () => void) => () => { action(); onClose(); };
  const canMerge = bulk.mode && bulk.selected.size >= 2;
  const checked = bulk.selected.has(id);
  return (
    <>
      {canMerge ? (
        <button className="context-menu-item" disabled={merging} onClick={run(() => onMerge([...bulk.selected]))}>
          <Copy24Regular style={{ fontSize: 16 }} /> Samenvoegen ({bulk.selected.size})
        </button>
      ) : (
        <button className="context-menu-item" disabled={merging} onClick={run(() => onChange(beginSelection(bulk, id)))}>
          <Copy24Regular style={{ fontSize: 16 }} /> Samenvoegen met…
        </button>
      )}
      {!bulk.mode ? (
        <button className="context-menu-item" onClick={run(() => onChange(beginSelection(bulk, id)))}>
          <CheckboxChecked24Regular style={{ fontSize: 16 }} /> Selecteren
        </button>
      ) : (
        <button className="context-menu-item" onClick={run(() => onChange(toggleSelection(bulk, id)))}>
          {checked
            ? <><CheckboxUnchecked24Regular style={{ fontSize: 16 }} /> Uitvinken</>
            : <><CheckboxChecked24Regular style={{ fontSize: 16 }} /> Aanvinken</>}
        </button>
      )}
      <div className="context-menu-divider" />
    </>
  );
}
