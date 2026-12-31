/// High precision exclusions shared by the local and neural tutorial paths.
/// Never use this to decide whether to execute or suppress a phone command.
enum GuideScope {
  eligible,
  otherDevice,
  resolved;

  static final _device = RegExp(
    r'^(?:請問|請教|幫我看看|我家裡的|我家的|家裡的|家裡|家中|我的|這台|那台|這個|那個|我兜的)*'
    r'(?:電視機?|電冰箱|冰箱|洗衣機|冷氣機?|電鍋|瓦斯爐|微波爐|收音機|烤箱|家用電話|市話|電話線|電腦|筆電|遙控器|衣櫃|行李箱)',
  );
  static final _phoneContext = RegExp(
    r'手機|行動電話|iphone|android|藍牙|bluetooth|投影|投放|鏡像|熱點|傳到|傳給|同步|line',
  );
  static final _resolved = RegExp(
    r'^(?:我的|我家裡的|家裡的|我|手機的|手機)?(?:wifi|網路|網絡|藍牙|行動網路)'
    r'(?:已經|現在|剛剛|終於)?(?:連上了|連接好|連好|接好|恢復正常|修好|可以用了|通了)了?(?:謝謝你?|感謝|多謝)?$',
  );

  static GuideScope classify(String text) {
    final q = text.toLowerCase().replaceAll(
      RegExp(r'[^a-z0-9\u3400-\u9fff]'),
      '',
    );
    if (_device.hasMatch(q) && !_phoneContext.hasMatch(q)) return otherDevice;
    if (_resolved.hasMatch(q) && !text.contains(RegExp(r'[?？]'))) {
      return resolved;
    }
    return eligible;
  }
}
