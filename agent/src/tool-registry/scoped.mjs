// The pi model and the external MCP server expose exactly these schemas.
const str = {type:"string"};
const integer = {type:"integer",minimum:0};
const object = (properties,required=[]) => ({type:"object",properties,required,additionalProperties:false});
import proposal from "./propose.json" with {type:"json"};
const selection = {card:str,revision:integer,start:integer,end:integer,page:integer,from_ms:integer,to_ms:integer,
 region:{type:"array",items:{type:"number"},minItems:4,maxItems:4}};
export const deskTools = [
 {name:"canvas_map",description:"Read visible card titles, positions, summaries, layers and relationships. Each connection gives the source and destination card IDs and, when set, their local edges. An omitted direction means forward; both and none describe two-way and undirected relationships. The optional color and show_label fields control appearance. Use base for proposals and revision for reading. Paginate with offset.",inputSchema:object({offset:integer,canvas_id:str})},
 {name:"source_slice",description:"Read a visible card at a revision. Text offsets are UTF-16, PDF page numbers start at 1, recording ranges are milliseconds. To inspect the one user-approved selection image, pass image=true.",inputSchema:object({...selection,canvas_id:str,image:{type:"boolean"}})},
 {name:"locate",description:"Move the open canvas to a verified card or source range.",inputSchema:object(selection,["card","revision"])},
 proposal,
];
