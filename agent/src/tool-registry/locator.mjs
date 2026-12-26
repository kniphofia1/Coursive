// A link and a locate request address the same content. Desk reads add a revision.
const index = { type: "integer", minimum: 0 };
export const coordinates = {
 card: {type:"string"}, start:index, end:index, page:{type:"integer",minimum:1}, from_ms:index, to_ms:index,
 region:{type:"array",items:{type:"number",minimum:0,maximum:1},minItems:4,maxItems:4},
};
import proposal from "./propose.json" with { type: "json" };
export const locator = proposal.inputSchema.properties.operations.items.properties.source;
