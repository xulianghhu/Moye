enum BodyFace {
  kai('全字齊楷', 'InkLeaf', 'OFL.txt'),
  ming('一點明體', 'InkColumnOne', 'IMing-IPA.txt'),
  genryu('源流明體 TC · 丹版', 'InkRiverTC', 'GenRyu-OFL.txt'),
  wenkai('霞鶩文楷 TC', 'InkCloudTC', 'LXGW-OFL.txt'),
  zhuque('朱雀仿宋', 'InkVermilion', 'Zhuque-OFL.txt'),
  serif('思源宋體 TC', 'InkSerifTC', 'Adobe-OFL.txt'),
  huninn('粉圓', 'InkPearl', 'Huninn-OFL.txt'),
  hei('昭源黑體', 'InkHarborSans', 'ChironHei-OFL.txt');

  const BodyFace(this.label, this.family, this.license);
  final String label;
  final String family;
  final String license;
}

const extendedKai = 'InkLeafExt';
const woodFamily = 'InkWood';
const coverageBytes = 0x110000 ~/ 8;
final bookFamilies = {
  for (final face in BodyFace.values) face.family: face.license,
  extendedKai: BodyFace.kai.license,
  woodFamily: null,
};
