const str={type:"string"}, num={type:"integer",minimum:0};
const strings={type:"array",items:str};
function tool(name,description,properties,required=[]){
 return {name,description,inputSchema:{type:"object",properties,required,additionalProperties:false}};
}
const write={task_id:str,request_id:str};
const rectangle={type:"array",items:{type:"number"},minItems:4,maxItems:4};
const option={type:"object",properties:{text:str,rationale:str},required:["text","rationale"],additionalProperties:false};
const question={type:"object",properties:{id:str,stem:str,options:{type:"array",items:option},answer:num,hint:str,topic:str,source_token:str},required:["stem","options","answer","source_token"],additionalProperties:false};
export const appTools=[
 tool("get_canvas","Read the authorized canvas and base without opening it.",{canvas_id:str,offset:num}),
 tool("list_material_pages","Inspect a local document's page count and a window of page dimensions and titles.",{canvas_id:str,path:str,offset:num,limit:{type:"integer",minimum:1,maximum:16}},["path"]),
 tool("read_material_page","Read one page and its text boxes. Request a PNG when visual details matter.",{canvas_id:str,path:str,page:{type:"integer",minimum:1},include_image:{type:"boolean"}},["path","page"]),
 tool("read_canvas_region","Render one visible-layer card or a rectangle clipped to the target canvas viewport, including handwriting.",{canvas_id:str,card_id:str,region:rectangle}),
 tool("list_annotations","List visible highlights and asides with their anchor state.",{canvas_id:str}),
 tool("create_course","Create a local course.",{...write,title:str,term:str,description:str},["title"]),
 tool("create_lecture","Create a lesson in the specified course.",{...write,course_id:str,title:str,date:str,order:num},["course_id","title"]),
 tool("attach_lecture_materials","Copy explicit local originals to the lesson's materials folder.",{...write,lecture_id:str,paths:{...strings,minItems:1,maxItems:32},kinds:strings},["lecture_id","paths"]),
 tool("list_quizzes","List practice sets and scores in the authorized courses.",{canvas_id:str,course_id:str,lecture_id:str}),
 tool("read_quiz_results","Read a set's scores, actual attempts and mistakes.",{canvas_id:str,quiz_id:str},["quiz_id"]),
 tool("create_quiz","Create a native practice set. Each question needs a source_token issued after reading original material.",{...write,canvas_id:str,course_id:str,lecture_id:str,title:str,difficulty:{enum:["easy","medium","hard"]},questions:{type:"array",items:question}},["title","difficulty","questions"]),
 tool("read_learning_memory","Read scoped study notes and preferences. Memory is never evidence.",{canvas_id:str,course_id:str,card_id:str}),
 tool("note_learning_progress","Update a real card's memory or append an observation to the authorized course or canvas.",{...write,canvas_id:str,course_id:str,card_id:str,summary:str,mastery:{enum:["learning","review","mastered",""]},open_questions:strings,observation:str}),
 tool("undo_action","Undo the task containing this receipt. Full trust accepts known receipts across paired sessions. Returns retained items and the number of unreadable receipts skipped.",{receipt_id:str},["receipt_id"]),
 tool("list_canvases","Discover canvas metadata.",{query:str,course_id:str,offset:num,limit:num}),
 tool("list_courses","List synced courses.",{query:str}),
 tool("list_lectures","List lessons and local recording/transcript readiness.",{course_id:str,query:str},["course_id"]),
 tool("list_schedule","Read schedule entries for courses in the authorized canvas, within an optional inclusive date range.",{canvas_id:str,from:str,to:str}),
 tool("propose_schedule","Add a reversible calendar item under the configured trust policy.",{title:str,due_date:str,due_time:str,kind:{enum:["task","homework","exam","activity","deadline"]},detail:str,course_id:str,lecture_id:str,...write},["title","due_date"]),
 tool("request_lecture_download","Request local video, slides or courseware within the session quota.",{lecture_ids:{type:"array",items:str,minItems:1,maxItems:32},kinds:{type:"array",items:{enum:["video","slides","courseware"]}},...write},["lecture_ids"]),
 tool("request_material_prepare","Request local transcription or separately consented MinerU processing of the bound file.",{canvas_id:str,path:str,action:{enum:["asr_clip","asr_full","mineru"]},range_ms:{type:"array",items:num,minItems:2,maxItems:2},...write},["canvas_id","path","action"]),
 tool("import_materials","Copy up to 32 explicit local study files into the bound canvas folder.",{canvas_id:str,paths:{type:"array",items:str,minItems:1,maxItems:32},target_subdir:str,...write},["paths"]),
 tool("organize_folder","Apply reversible mkdir, move or rename operations in the bound materials tree.",{canvas_id:str,ops:{type:"array",minItems:1,maxItems:32,items:{type:"object",properties:{op:{enum:["mkdir","move","rename"]},path:str,to:str},required:["op","path"],additionalProperties:false}},...write},["ops"]),
 tool("list_folder","Browse the bound canvas materials folder.",{canvas_id:str,path:str,query:str}),
 tool("search_library","Search indexed study material. Read a passage to obtain source evidence.",{query:str,course_id:str,canvas_id:str,kinds:strings,limit:num},["query"]),
 tool("read_transcript","Read a bounded transcript in milliseconds and obtain a source token.",{canvas_id:str,lecture_id:str,from_ms:num,to_ms:num,expected_fingerprint:str},["lecture_id"]),
 tool("read_material_passage","Read UTF-16 text coordinates of a canvas material and obtain a source token.",{canvas_id:str,path:str,offset:num,limit:num,expected_fingerprint:str},["canvas_id","path"]),
 tool("create_canvas","Create a canvas. Pass open_in_app=false to keep the current view.",{title:str,course_id:str,open_in_app:{type:"boolean"},...write},["title"]),
 tool("open_canvas","Open a target under the configured trust policy. Poll get_action_status for its foreground binding.",{canvas_id:str,...write},["canvas_id"]),
 tool("get_action_status","Read the state and receipt of a request from this session.",{request_id:str},["request_id"]),
];
