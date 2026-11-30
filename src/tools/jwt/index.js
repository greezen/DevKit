import { mountPanel } from '../../tool-panel.js';
import { decodeJwt, jwtAlgorithms, signJwt, verifyJwt } from './transform.js';

const token = { name: 'token', label: 'JWT', type: 'textarea', rows: 5, placeholder: 'header.payload.signature' };
const algorithm = { name: 'algorithm', label: 'HMAC 算法', options: jwtAlgorithms.map((id) => [id, id]), initial: 'HS256' };
const secret = { name: 'secret', label: '密钥（UTF-8 文本）', type: 'password', placeholder: '输入共享密钥' };

export default {
  id: 'jwt', title: 'JWT 编解码', subtitle: '查看 JWT 内容，或使用 HMAC 密钥签发和验证签名。',
  icon: 'jwt', order: 30, group: '安全与摘要',
  mount(container, ctx) {
    return mountPanel(container, ctx, [
      {
        name: '解码', action: '解码 JWT', outputTitle: 'Header 与 Payload', fields: [token],
        run: ({ token }) => {
          const { headerText, payloadText } = decodeJwt(token);
          return { text: 'Header\n' + headerText + '\n\nPayload\n' + payloadText, note: '仅解码，未验证签名。' };
        },
      },
      {
        name: '签发', action: '生成 JWT', outputTitle: '签名后的 JWT',
        fields: [algorithm, { name: 'payload', label: 'Payload（JSON 对象）', type: 'textarea', rows: 5, initial: '{\n  "sub": "example"\n}' }, secret],
        run: ({ payload, algorithm, secret }) => signJwt(payload, algorithm, secret),
      },
      {
        name: '验签', action: '验证签名', outputTitle: '验签结果', fields: [token, algorithm, secret],
        run: async ({ token, algorithm, secret }) => {
          if (!await verifyJwt(token, algorithm, secret)) throw new Error('签名验证失败，请核对 JWT 和密钥');
          return { text: '签名验证通过', note: '仅校验签名。过期时间、签发方及受众需按业务规则校验。' };
        },
      },
    ]);
  },
};
