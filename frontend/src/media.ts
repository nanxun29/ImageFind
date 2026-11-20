export type MediaType = 'all' | 'image' | 'video';
export const MEDIA_UPLOAD_ACCEPT = 'video/*,image/jpeg,image/png,image/webp,image/gif,image/bmp,image/tiff,image/heic,image/heif,.jpg,.jpeg,.png,.webp,.gif,.bmp,.tif,.tiff,.heic,.heif,.mkv,.avi,.wmv,.ts,.m2ts';
export function isImageMedia(value:{media_type?:string}){return value.media_type==='image'}
export function isSupportedMediaFile(file:{name:string}){return /\.(3gp|asf|avi|flv|m2ts|m4v|mkv|mov|mp4|mpeg|mpg|mts|ogv|ts|vob|webm|wmv|jpg|jpeg|png|gif|webp|bmp|tif|tiff|heic|heif)$/i.test(file.name)}
