// A file fetched for a guest (lib/guestFiles) sits in this tab under a random address, so it has to be saved under its
// name here. Returns false for a normal signed address, which already carries the name.
export function saveFetched(url: string, name: string) {
  if (!url.startsWith('blob:')) return false;
  const link = document.createElement('a');
  link.href = url;
  link.download = name;
  link.hidden = true;
  document.body.appendChild(link);
  link.click();
  link.remove();
  setTimeout(() => URL.revokeObjectURL(url), 60000);
  return true;
}
