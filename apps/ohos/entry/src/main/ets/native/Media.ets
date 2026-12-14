import { common } from '@kit.AbilityKit';
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import { util } from '@kit.ArkTS';

export interface InboxFile {
  path: string;
  name: string;
  size: number;
  sender: string;
}

export async function receiveData(board: pasteboard.SystemPasteboard, data: pasteboard.PasteData): Promise<void> {
  try {
    const property = data.getProperty();
    property.shareOption = pasteboard.ShareOption.LOCALDEVICE;
    property.tag = 'dev.sdutwsl.cliport';
    data.setProperty(property);
    await board.setData(data);
  } catch (error) {
    throw new Error('写入剪贴板失败。' + (error as Error).message);
  }
}

export async function receiveImage(board: pasteboard.SystemPasteboard, encoded: string,
  canWrite: () => boolean): Promise<void> {
  try {
    const bytes = await new util.Base64Helper().decode(encoded);
    const source = image.createImageSource(bytes.buffer as ArrayBuffer);
    try {
      const pixels = await source.createPixelMap();
      try {
        if (canWrite()) {
          await receiveData(board, pasteboard.createData(pasteboard.MIMETYPE_PIXELMAP, pixels));
        }
      } finally {
        await pixels.release();
      }
    } finally {
      await source.release();
    }
  } catch (error) {
    throw new Error('图片解码失败。' + (error as Error).message);
  }
}

// A document grant is scoped to the selected URI. Only the temporary copy
// inside this app's sandbox is passed to Rust, and only until delivery finishes.
export async function sendSelected(ctx: common.UIAbilityContext, asImage: boolean,
  send: (path: string) => Promise<void>): Promise<void> {
  try {
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    if (asImage) {
      options.fileSuffixFilters = ['.png'];
    }
    const files = await new picker.DocumentViewPicker(ctx).select(options);
    if (!files.length) {
      return;
    }
    const name = new fileUri.FileUri(files[0]).name;
    if (!name || name === '.' || name === '..' || name.includes('/') || name.includes('\\')) {
      throw new Error('无法使用此文件名');
    }
    const file = await fs.open(files[0], fs.OpenMode.READ_ONLY);
    try {
      const info = await fs.stat(file.fd);
      if (!info.isFile() || info.size > (asImage ? 12 : 512) * 1024 * 1024) {
        throw new Error('PNG 最大 12 MiB，单个普通文件最大 512 MiB');
      }
      const temp = await fs.mkdtemp(ctx.cacheDir + '/transfer-XXXXXX');
      try {
        const path = temp + '/' + name;
        await fs.copyFile(file.fd, path);
        await send(path);
      } finally {
        await fs.rmdir(temp);
      }
    } finally {
      await fs.close(file);
    }
  } catch (error) {
    throw new Error('读取所选文件失败。' + (error as Error).message);
  }
}

export async function exportFile(ctx: common.UIAbilityContext, file: InboxFile): Promise<boolean> {
  try {
    const options = new picker.DocumentSaveOptions();
    options.newFileNames = [file.name];
    const targets = await new picker.DocumentViewPicker(ctx).save(options);
    if (!targets.length) {
      return false;
    }
    const target = await fs.open(targets[0], fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      await fs.copyFile(file.path, target.fd);
    } finally {
      await fs.close(target);
    }
    return true;
  } catch (error) {
    throw new Error('无法导出文件。' + (error as Error).message);
  }
}
