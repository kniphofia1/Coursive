import proposal from "./tool-registry/propose.json" with {type:"json"};

export const teachingPlanSchema = proposal.inputSchema.properties.operations.items.properties.teaching_plan;
export const teachingAdvice = "新图卡必填 teaching_plan，四项各不超过 240 字。用 bottleneck 指出一个容易误解的概念，用 interaction 说明学习者改变什么、会观察到什么。visual_mapping 说明占七成画面的主图如何解释概念。initial_example 给出取自材料的例题和具体初值，在源码中预填并显示结果。禁止空白表单。给相关公式、图形和数值加相同的 data-focus 键，悬停或点按会联动高亮。";

// Both the scoped assistant and the app bridge use the public proposal contract.
export function validateWidgetProposal(op) {
  const creating = op?.op === "add_widget_card";
  if (creating) {
    const plan = op.teaching_plan;
    if (!plan || typeof plan !== "object" || Object.keys(plan).length !== teachingPlanSchema.required.length ||
        teachingPlanSchema.required.some(key => typeof plan[key] !== "string" || !plan[key].trim() ||
          [...plan[key]].length > teachingPlanSchema.properties[key].maxLength)) throw Error(teachingAdvice);
  } else if (op?.teaching_plan !== undefined) {
    throw Error("teaching_plan 仅用于新图卡");
  } else if (op?.op !== "update" || !["html","svg"].includes(op.format) || op.text === undefined) {
    return false;
  }
  if (!["html","svg"].includes(op.format) || typeof op.text !== "string" || !op.text.trim() || Buffer.byteLength(op.text) > 256*1024)
    throw Error("图卡需要 HTML 或 SVG 源码，最多 256 KiB");
  return true;
}
