// Run under GJS with two isolated headless profiles from tests/gnome.py.
import Gio from 'gi://Gio';
import {ClipboardSync, command} from '../apps/gnome/cliport@sdutwsl.github.io/sync.js';

function check(condition) {
    if (!condition)
        throw new Error('GNOME clipboard invariant failed');
}
const [binary, profile, peer] = ARGV;
const local = [binary, '--data-dir', profile];
const remote = [binary, '--data-dir', peer];
const call = (argv, request) => command(argv, request, new Gio.Cancellable());
let text = 'private at startup';
let writes = 0;
let unlocked = true;
const bridge = new ClipboardSync(local, {
    read: async () => text,
    write: value => { text = value; writes++; },
}, () => unlocked);
await bridge.tick();
check(await call(remote, {op: 'read'}) === null);
text = 'Hello from GNOME 🌍';
await bridge.tick();
check((await call(remote, {op: 'read'})).text === text);
await call(remote, {op: 'send', text: 'reply'});
await bridge.tick();
await bridge.tick();
check(text === 'reply' && writes === 1);
check((await call(local, {op: 'status'})).sent === 1);
unlocked = false;
text = 'locked';
await bridge.tick();
unlocked = true;
await bridge.tick();
await call(local, {op: 'pause', paused: true});
text = 'during pause';
await bridge.tick();
await call(local, {op: 'pause', paused: false});
await bridge.tick();
text = '123456';
await bridge.tick();
await bridge.tick();
check((await call(local, {op: 'status'})).sent === 1);
bridge.close();
text = 'disabled';
await bridge.tick();
check((await call(local, {op: 'status'})).sent === 1);
print('GJS daemon bridge, startup, echo suppression, pause, lock and content filtering passed');
