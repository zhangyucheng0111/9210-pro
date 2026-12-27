// Loaded explicitly by the 9210 RPC client. Pi owns the model, dialogue
// and tool loop. The app answers tool requests over the existing RPC pipe.
import { Type } from "@earendil-works/pi-ai";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

export default function (pi: ExtensionAPI) {
  const scope = process.env.STUDIO_9210_SCOPE;
  const tool = (name: string, label: string, description: string, parameters: any) => {
    pi.registerTool({
      name, label, description, parameters,
      async execute(_id, params, signal, _update, ctx) {
        if (signal?.aborted || !ctx.hasUI) throw new Error("9210 窗口不可用");
        const result = await ctx.ui.editor("9210.v1", JSON.stringify({name, params}));
        if (!result || signal?.aborted) throw new Error("9210 已取消请求");
        const reply = JSON.parse(result);
        if (!reply.ok) throw new Error(reply.error || "操作未通过本机检查");
        return {content: [{type:"text", text: JSON.stringify(reply.data)}], details: {}};
      }
    });
  };
  const obj = (fields: any) => Type.Object(fields, {additionalProperties:false});
  const optional = Type.Optional;
  const str = Type.String();
  const rows = Type.Array(Type.Integer({minimum:1}));
  const changes = Type.Array(obj({
    op: Type.String({description:"set / motion / program / copy / move / delete / insertWait，程序库还支持 insert / tipPairs"}),
    rows: optional(rows),
    children: optional(Type.Array(Type.Integer({minimum:1}),{description:"set 可选，循环内的子步骤行号"})),
    after: optional(Type.Integer({description:"0 为开头，-1 为末尾，其余为本轮开始前的行号"})),
    values: optional(Type.Record(Type.String(),Type.Unknown(),{description:"set 按 editable 改参数。吹样量 blowout，吹样前上抬 pre_blow_lift_mm，吹样前等待 pre_blow_wait_s，移除吹样用 blowout:false。motion 用 BlowSpeed 等通用速度对象，program 用 table。insertWait 传 wait_time 秒。"})),
    steps: optional(Type.Array(Type.Record(Type.String(),Type.Unknown()),{description:"insert 使用 action 和对应字段"})),
    from: optional(Type.Integer()), to: optional(Type.Integer()),
    pairs: optional(Type.Array(Type.Array(str,{minItems:2,maxItems:2})))
  }), {maxItems:200});
  if (scope === "library") {
    tool("studio_catalog","查阅程序库","查阅目录、台面、当前选择、已保存程序 P 编号及本次草稿 D 编号。",obj({}));
    tool("studio_read","核对程序","按目录编号查阅指定程序或草稿的可编辑参数、辅助功能和循环内步骤。只读取用户任务需要的内容。",obj({
      refs:Type.Array(str,{minItems:1,maxItems:4,uniqueItems:true})
    }));
    tool("studio_preview","提交待确认草稿","在本机校验并预览。create 独立新建并传 table，copy 复制指定来源，update 修改已查阅的来源。已有草稿用 update 和 D 编号。根目录用空字符串。不能直接保存或运行。",obj({
      plans:Type.Array(obj({
        op:Type.String({description:"create / copy / update"}),
        source:optional(Type.String({description:"先用 studio_read 查阅的 P 或 D 编号"})),
        name:optional(str),folder:optional(str),newFolder:optional(Type.Boolean()),
        table:optional(Type.Integer()),edits:optional(changes)
      }),{minItems:1,maxItems:12})
    }));
  } else if (scope === "local") {
    tool("studio_steps","查看编辑范围","查看当前授权范围的可编辑参数、辅助功能、循环内步骤和原行号。",obj({}));
    tool("studio_preview_steps","提交步骤草稿","只在已查阅的范围内提出修改。用户核对确认后才能保存。",obj({edits:changes}));
  }
  if (scope === "local" || scope === "library") {
    tool("studio_question","请用户选择","信息不足时提出一个问题和可选答案。提交问题后结束本轮，等用户回复。",obj({
      question:str,choices:Type.Array(str,{minItems:2,maxItems:4})
    }));
  }
}
