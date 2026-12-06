import { Controller } from '@hotwired/stimulus';

const ACTION_LABELS = {
  enable: '有効化',
  disable: '無効化',
  delete: '削除',
  copy: 'ローカルにコピー'
};

// 一覧のチェックボックスをまとめて選び、選んだものへの一括操作を、実行の前に確かめる
export default class extends Controller {
  static targets = ['all', 'item', 'action'];

  toggleAll() {
    this.itemTargets.forEach((checkbox) => {
      checkbox.checked = this.allTarget.checked;
    });
  }

  toggleItem() {
    const checked = this.checkedCount();

    this.allTarget.checked = checked === this.itemTargets.length;
    this.allTarget.indeterminate = checked > 0 && checked < this.itemTargets.length;
  }

  // 実行ボタンのclickで呼ぶ。操作か絵文字を選んでいないとき、確認で取り消したときは送信しない
  confirm(event) {
    const action = this.actionTarget.value;
    const count = this.checkedCount();

    if (!action) {
      alert('操作を選択してください');
      event.preventDefault();
      return;
    }
    if (count === 0) {
      alert('絵文字を選択してください');
      event.preventDefault();
      return;
    }

    let question = `選択された${count}個の絵文字を${ACTION_LABELS[action]}しますか？`;
    if (action === 'delete') question += '\n\n削除操作は取り消すことができません。';
    if (!window.confirm(question)) event.preventDefault();
  }

  checkedCount() {
    return this.itemTargets.filter((checkbox) => checkbox.checked).length;
  }
}
