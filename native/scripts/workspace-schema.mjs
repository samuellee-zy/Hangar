// Project the working Electron setting and key tables into the native bundle at build time.
import { rolldown } from 'rolldown';
import { resolve } from 'node:path';
import { writeFile } from 'node:fs/promises';
const root = resolve('..');
const input = 'hangar:schema';
const build = await rolldown({
  input, platform: 'node', resolve: {alias: {'@shared': root+'/src/shared', '@core': root+'/src/core'}},
  plugins: [{name: 'workspace-schema', resolveId(id) { if (id === input) return id; },
    load(id) { if (id === input) return `
      export { KEY_ACTIONS } from '@core/keyboard/keymap';
      export { DEFAULT_PREFERENCES } from '@core/config/preferences';
      export { CONTROL_COMMAND_TYPES } from '@core/runtime/control';
      export { commandTypes } from '@core/commands';`; }}],
});
try {
  const {output} = await build.generate({ format:'esm' });
  const {KEY_ACTIONS, DEFAULT_PREFERENCES, commandTypes, CONTROL_COMMAND_TYPES} = await import('data:text/javascript;base64,'+Buffer.from(output[0].code).toString('base64'));
  const actions = KEY_ACTIONS.filter(a=>a.id !== 'ai-search');
  const defaults = structuredClone(DEFAULT_PREFERENCES);
  delete defaults.keyboard.bindings['ai-search'];
  delete defaults.appearance.aiPanelWidth;
  await writeFile(resolve(process.argv[2],'schema.json'), JSON.stringify({actions,defaults}));
  if (process.argv[3]) {
    const leaves = (obj,path='')=>Object.entries(obj).flatMap(([key,v])=> v && typeof v==='object' && !Array.isArray(v) ? leaves(v,path+key+'.') : [path+key]);
    const destinations = [
      [/^((drag|begin|end|cancel|drop)-.*|resize-pane|reset-splits|toggle-layout-shape|move-pane|focus-pane|close-pane|cycle-pane|reopen-pane|split|toggle-maximise-pane|open-in-new-pane)$/, "WorkspaceGrid.swift and layout.rs", "Use four panes. Compare order, focus and both divider proportions. Undo or reopen where available."],
      [/^(meeting-control|open-conversation)$/, "Lab.swift, ChromiumPane.swift and PageInspection.inc", "Use two signed-in accounts. Confirm the requested call or conversation belongs to the named service."],
      [/^(open-inbox|close-inbox)$/, "ChatsView.swift and Lab.swift", "Open Chats, select a conversation, type a draft, return to the workspace and reopen."],
      [/^(sync-now|resolve-sync)$/, "ConfigSync.swift", "Change both copies of a private fixture clone, resolve the conflict and repeat after a failed push."],
      [/^(rebind|open-shortcuts)$/, "NativeCommands.swift and WorkspaceSettings.swift", "Rebind an action, restart and check both the new chord and a site-owned chord."],
      [/^(set-dnd|mute-service|mark-read|mark-all-read|open-activity|focus-next-unread)$/, "Lifecycle.swift, Lab.swift and ConnectorProbe.swift", "Compare banner, count, Activity, Dock and status item before and after marking a service read."],
      [/^(find|open-find|close-find|zoom|print|navigate|reload-service|pop-out-service|sleep-service|sleep-others)$/, "NativeCommands.swift, ChromiumPane.swift and Chromium.mm", "Invoke the operation on the second account pane. Repeat with a pop-out and after wake."],
      [/^(export-config|import-config|choose-service-icon|reset-service-icon|clear-account-cache|sign-out-account|purge-orphan-partitions)$/, "Profile.swift and WorkspaceSettings.swift", "Use a disposable account, exercise the file chooser or confirmation, and inspect only that account after restart."],
      [/^(set-account-adblock|update-service|rename-service|rename-account|remove-service|add-service|add-custom-service|duplicate-service)$/, "ServiceSettings.swift, WorkspaceSettings.swift and workspace_edit.rs", "Change one of two similarly named connections and verify which settings and website login are shared."],
      [/^(reveal-download|choose-folder|reveal-path|reveal|make-default-mail-app)$/, "Downloads.swift, WorkspaceSettings.swift and installer/Install.swift", "Select a local fixture, confirm the intended Finder location or selected scheme handler, and restore the prior choice."],
      [/workspace|folder|move-item|toggle-rail|show-.*menu/, "Lab.swift, WorkspaceSettings.swift and workspace_edit.rs", "Use a populated workspace. Exercise the rail or Settings, verify membership and order, then reopen."],
    ];
    const behavior = c => destinations.find(([re])=>re.test(c))?.slice(1) ?? ["Lab.swift, NativeCommands.swift and WorkspaceSettings.swift", "Invoke the originating control, check its target and dismiss it from the keyboard."];
    const sections = [
      '## Menu actions and shortcuts','',
      '| Action | Default chord | Menu | Acceptance |','| --- | --- | --- | --- |',
      ...actions.map(a=>`| ${a.label} | ${a.defaultChord.replaceAll('|','&#124;') || 'Unbound'} | ${a.menu || 'Palette'} | Invoke \`${a.id}\` from the native action list and its assigned chord. Compare the focused pane and persisted state. |`),
      '', '## Configuration', '', '| Portable preference or local override | Native acceptance |','| --- | --- |',
      ...leaves(defaults).filter(k=>!k.startsWith('keyboard.bindings.')).map(k=>`| \`${k}\` | Import the value, change it in Settings, restart and exercise the associated behavior. |`),
      '', '## Command inventory', '', 'The reference dispatch lives in src/main/window/commands and src/core/commands.ts. Exercise each operation through its originating control with two accounts and a populated workspace. Compare the result, including focus, persistence and errors, with Electron.', '',
      '| Command | Native implementation or review location | Acceptance scenario |','| --- | --- | --- |',
      ...commandTypes().filter(c=>!['open-ai','close-ai'].includes(c)).map(c=>`| \`${c}\` | ${behavior(c).join(' | ')} |`),
      '', '## External controls', '', 'ControlSocket.swift validates same-user clients and Lab.swift handles the allowlisted commands. Open the private socket, read the initial state, invoke each operation with a valid target and repeat with an invalid target. Verify errors and subsequent state updates.', '',
      ...[...CONTROL_COMMAND_TYPES].map(c=>`- \`${c}\``),
      '', '## URLs and command line', '', 'automation.rs resolves the following verbs. HangarApp.swift forwards command-line requests to a running workspace and Lab.swift applies each intent. Exercise each on cold launch and with the app running.', '',
      '| URL | CLI | Expected result |','| --- | --- | --- |',
      '| hangar://show | Direct URL | Show the workspace window. |',
      '| hangar://open/ID?pane=new | --open ID --new-pane | Open the selected connection in a new pane. |',
      '| hangar://workspace/NAME | --workspace NAME | Restore the named workspace and its focused pane. |',
      '| hangar://dnd/on?for=15 | --dnd on --for 15 | Count quietly for 15 minutes. Verify off and tomorrow as well. |',
      '| hangar://mute/ID?for=15 | --mute ID --for 15 | Mute the named service until the requested time. |',
      '| hangar://unmute/ID | --unmute ID | Restore its prior notification level. |',
      '| hangar://read/ID | --mark-read ID | Clear the selected count. Repeat for all. |',
      '| mailto:address | System URL handler | Open the selected mail service with recipient, subject and body. |',
      '', '## Mac entry points', '', 'Exercise AppKit About, Services, Hide, Hide Others, Show All, Quit, Undo, Redo, Cut, Copy, Paste, Paste and Match Style, Select All, Minimise, Zoom and Bring All to Front. Test Go service and workspace positions, Show Hangar after closing a window, Dock unread items and Do Not Disturb. The host entry points are HangarApp.swift, NativeCommands.swift, Lifecycle.swift and MacIntegration.swift.',

    ];
    await writeFile(process.argv[3], '# Native parity inventory\n\nGenerated from the local Electron command, preference and keyboard tables. Implementation evidence and remaining gates are in delivery.md.\n\n'+sections.join('\n')+'\n');
  }
} finally {await build.close();}
