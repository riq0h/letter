import { Controller } from '@hotwired/stimulus';

// プロフィールリンクの入力欄を増やす・減らす
export default class extends Controller {
  static targets = ['list', 'item', 'removeButton'];
  static values = { max: { type: Number, default: 5 } };

  connect() {
    this.updateRemoveButtons();
  }

  add() {
    if (this.itemTargets.length >= this.maxValue) {
      alert(`プロフィールリンクは最大${this.maxValue}個まで設定できます。`);
      return;
    }

    const item = this.itemTargets[0].cloneNode(true);
    item.querySelectorAll('input').forEach((input) => {
      input.value = '';
    });
    this.listTarget.appendChild(item);
    this.updateRemoveButtons();
  }

  remove(event) {
    event.currentTarget.closest('[data-profile-links-target="item"]').remove();
    this.updateRemoveButtons();
  }

  // 欄が1つだけのときは、削除ボタンを出さない
  updateRemoveButtons() {
    const single = this.itemTargets.length <= 1;
    this.removeButtonTargets.forEach((button) => button.classList.toggle('hidden', single));
  }
}
