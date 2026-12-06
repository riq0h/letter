import { Controller } from '@hotwired/stimulus';

// 読み込めなかった画像を、枠ごと隠す。このコントローラが動き出す前に読み込みに失敗した画像も隠す
export default class extends Controller {
  static targets = ['image'];

  imageTargetConnected(image) {
    if (image.complete && image.getAttribute('src') && image.naturalWidth === 0) this.hide();
  }

  hide() {
    this.element.style.display = 'none';
  }
}
