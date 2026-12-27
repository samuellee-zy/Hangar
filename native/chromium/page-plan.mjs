import { writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { rolldown } from 'rolldown';
import { catalog } from '../../src/shared/catalog.ts';
import { probeScript } from '../../src/core/services/meeting.ts';
import { conversationProbeScript, openConversationScript } from '../../src/core/services/conversations.ts';
const output=process.argv[2];
const build=await rolldown({input:'chromium/page-tools.mjs',platform:'neutral'});
try {await build.write({file:join(output,'page-tools.js'),format:'iife',name:'HangarPage'});} finally {await build.close();}
const rules=Object.fromEntries(catalog.map(entry=>{
  const spec={xVideo:entry.id==='x'||undefined,meeting:entry.meeting,conversations:entry.conversations,unread:entry.unread};
  const meeting=entry.meeting ? probeScript(entry.meeting) : 'null';
  const rows=entry.conversations ? conversationProbeScript(entry.conversations) : 'null';
  return [entry.id,{inspect:`HangarPage.inspect(${JSON.stringify(spec)},${meeting},${rows},unloading)`,meeting:entry.meeting,open:entry.conversations ? openConversationScript(entry.conversations,"HANGAR_CONVERSATION_ID") : null}];
}));
await writeFile(join(output,'page-rules.json'),JSON.stringify(rules));
