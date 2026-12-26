import assert from "node:assert/strict";
import test from "node:test";
import { appearanceConfirmation } from "./web/ops/common.js";

test("appearance status compares the last Mac observation with the current command", () => {
  const saved = { adopted: true, actualStage: "adult" };
  function status(mode, displayed, applied, save = saved) {
    return appearanceConfirmation({
      save,
      appearanceControl: { mode, version: 2 },
      reportedAppearance: displayed === null ? null : { displayStage: displayed, appliedAppearanceVersion: applied },
    });
  }
  assert.equal(status("kitten", null), "等待 Mac 上报外观");
  assert.equal(status("kitten", "adult", -1), "等待 Mac 应用");
  assert.equal(status("kitten", "adult", 1), "等待 Mac 应用，上次上报 v1");
  assert.equal(status("kitten", "kitten", 2), "Mac 已确认指令版本");
  assert.equal(status("kitten", "adult", 2), "版本已确认，上报外观与目标不符");
  assert.equal(status("auto", "adult", 2), "Mac 已确认指令版本");
  assert.equal(status("auto", "kitten", 2), "版本已确认，上报外观与目标不符");
  assert.equal(status("adult", "carrier", 2, { adopted: false }), "Mac 已确认指令版本");
  assert.equal(status("adult", "carrier", 2, null), "Mac 已确认指令版本");
  assert.equal(status("auto", "adult", 3), "Mac 上报版本 v3 与指令不一致");
});
