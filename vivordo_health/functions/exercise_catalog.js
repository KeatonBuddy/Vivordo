"use strict";

/**
 * Builds the `exercise_catalog/current` document body.
 *
 * Entry order is preserved: the Circle challenge picker renders the catalog
 * unsorted, so the stored order is what users see.
 *
 * Each entry may carry `o`, its preset option groups in display order:
 * `[{g: "Position", v: ["Seated", "Standing"]}]`. Empty groups are dropped.
 *
 * @param {Array<{n: string, c: string, o: Array}>} entries Exercises, in
 *     display order.
 * @param {number} version Catalog version, bumped on every write.
 * @return {{version: number, exercises: Array<Object>}} Body.
 */
function buildCatalogDocument(entries, version) {
  const exercises = entries.map((entry, index) => {
    const name = String(entry.n || "").trim();
    if (!name) {
      throw new Error(`entry ${index} has no name`);
    }
    const category = String(entry.c || "").trim();
    const groups = (entry.o || []).map((group) => ({
      g: String(group.g || "").trim(),
      v: (group.v || []).map((v) => String(v).trim()).filter(Boolean),
    })).filter((group) => group.g && group.v.length);
    const built = {n: name, c: category || "Other"};
    if (groups.length) built.o = groups;
    return built;
  });

  return {version, exercises};
}

module.exports = {buildCatalogDocument};
