import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

export class Options {
  name: string = 'HarmonyOS · Cliport';
  mdns: boolean = true;
  relay: string = '';
  rich: boolean = false;
  receiveFiles: boolean = false;
  history: boolean = false;
}

export async function loadOptions(ctx: common.UIAbilityContext): Promise<Options> {
  try {
    const store = await preferences.getPreferences(ctx, { name: 'cliport' });
    const options = new Options();
    options.name = (await store.get('name', options.name)) as string;
    options.mdns = (await store.get('mdns', true)) as boolean;
    options.relay = (await store.get('relay', '')) as string;
    options.rich = (await store.get('rich', false)) as boolean;
    options.receiveFiles = (await store.get('files', false)) as boolean;
    options.history = (await store.get('history', false)) as boolean;
    return options;
  } catch (error) {
    throw new Error('无法读取设置。' + (error as Error).message);
  }
}

export async function saveOptions(ctx: common.UIAbilityContext, options: Options): Promise<void> {
  try {
    const store = await preferences.getPreferences(ctx, { name: 'cliport' });
    await store.put('name', options.name);
    await store.put('mdns', options.mdns);
    await store.put('relay', options.relay);
    await store.put('rich', options.rich);
    await store.put('files', options.receiveFiles);
    await store.put('history', options.history);
    await store.flush();
  } catch (error) {
    throw new Error('无法保存设置。' + (error as Error).message);
  }
}
