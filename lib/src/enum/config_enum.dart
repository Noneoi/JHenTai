enum ConfigEnum {
  /// app update
  firstOpenInited('firstOpenInited'),
  renameDownloadMetadata('renameDownloadMetadata'),
  migrateGalleryHistory('migrateGalleryHistory'),
  migrateStorageConfig('migrateStorageConfig'),
  renameGallerysPageLogicKey('renameGallerysPageLogicKey'),
  tapZoneGuideShown('tapZoneGuideShown'),

  /// settings
  favoriteSetting('favoriteSetting'),
  advancedSetting('advancedSetting'),
  downloadSetting('downloadSetting'),
  EHSetting('EHSetting'),
  mouseSetting('mouseSetting'),
  networkSetting('networkSetting'),
  performanceSetting('performanceSetting'),
  preferenceSetting('preferenceSetting'),
  ranklistSetting('ranklistSetting'),
  readSetting('readSetting'),
  securitySetting('securitySetting'),
  siteSetting('siteSetting'),
  styleSetting('styleSetting'),
  superResolutionSetting('SuperResolutionSetting'),
  userSetting('userSetting'),
  archiveBotSetting('archiveBotSetting'),
  keyboardShortcutSetting('keyboardShortcutSetting'),
  downloadSearchPageType('downloadSearchPageType'),
  windowFullScreen('windowFullScreen'),
  windowMaximize('windowMaximize'),
  windowWidth('windowWidth'),
  windowHeight('windowHeight'),
  leftColumnWidthRatio('leftColumnWidthRatio'),
  frameRateMode('frameRateMode'),

  /// config
  ehCookie('eh_cookies'),
  searchConfig('searchConfig'),
  dismissVersion('dismissVersion'),
  readIndexRecord('readIndexRecord'),
  pageBookmark('pageBookmark'),
  quickSearch('quickSearch'),
  oldGalleryHistory('history'),
  searchHistory('searchHistory'),
  myTagsSetting('MyTagsSetting'),
  builtInBlockedUser('builtInBlockedUser'),
  ranklistCooldown('ranklistCooldown'),
  galleryMetadataCooldown('galleryMetadataCooldown'),
  favoriteCooldown('favoriteCooldown'),
  lastGalleryDownloadGroup('lastGalleryDownloadGroup'),
  macDownloadNotificationsEnabled('macDownloadNotificationsEnabled'),

  /// page config
  downloadPageBodyType('downloadPageGalleryType'),
  displayArchiveGroups('displayArchiveGroups'),
  displayGalleryGroups('displayGalleryGroups'),
  enableSearchHistoryTranslation('enableSearchHistoryTranslation'),
  tagTranslationServiceLoadingState('TagTranslationServiceLoadingState'),
  tagTranslationServiceTimestamp('TagTranslationServiceTimestamp'),
  tagSearchOrderOptimizationServiceVersion('TagTranslationServiceVersion'),
  tagSearchOrderOptimizationServiceLoadingState('TagSearchOrderOptimizationServiceLoadingState'),
  displayBlockingRulesGroup('displayBlockingRulesGroup'),

  /// cache
  isSpreadPage('isSpreadPage'),
  galleryImageHash('galleryImageHash'),

  /// Local search result positions
  searchResumePosition('searchResumePosition'),
  searchResumeEhCooldown('searchResumeEhCooldown'),
  searchResumeExCooldown('searchResumeExCooldown'),
  ;

  final String key;

  const ConfigEnum(this.key);

  /// Both desktop and mobile search store their settings under this [searchConfig] subkey.
  static const searchPageSubKey = 'search';

  static ConfigEnum from(String key) {
    return ConfigEnum.values.firstWhere((element) => element.key == key);
  }
}
