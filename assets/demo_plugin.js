// 演示用音源（MusicFree 插件格式）
// 作用：验证 JS 运行时 + 网络桥接 + 下载链路是否正常
module.exports = {
  platform: '演示源',
  version: '0.2.0',
  supportedSearchType: ['music'],

  async search(query, page, type) {
    let probe = '';
    try {
      const res = await axios.get('https://www.baidu.com', { timeout: 8000 });
      probe = '✅ 网络桥接正常 (HTTP ' + res.status + ')';
    } catch (e) {
      probe = '❌ 网络桥接失败: ' + String((e && e.message) || e);
    }

    const data = [
      {
        id: 'probe',
        title: '自检：' + probe,
        artist: '演示源',
        album: '如果你看到这行，说明 JS 运行起来了',
        qualities: [{ type: '128k' }]
      }
    ];

    for (let i = 0; i < 10; i++) {
      data.push({
        id: 'demo-' + i,
        title: query + ' 演示结果 ' + (i + 1),
        artist: '演示歌手 ' + (i + 1),
        album: '演示专辑',
        qualities: [{ type: '128k' }, { type: '320k' }, { type: 'flac' }]
      });
    }

    return { isEnd: true, data: data };
  },

  // 返回一个公开的示例音频，用来验证下载进度和文件写入
  async getMediaSource(item, quality) {
    return 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-1.mp3';
  }
};