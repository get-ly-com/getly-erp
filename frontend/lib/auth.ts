import type { NextApiRequest } from 'next';

export async function getCurrentTenant(req: NextApiRequest): Promise<any> {
  try {
    const authHeader = req.headers.authorization;
    if (!authHeader) return null;

    const token = authHeader.replace('Bearer ', '');

    // Decode JWT and extract tenant from payload
    const parts = token.split('.');
    if (parts.length !== 3) return null;

    const decoded = JSON.parse(
      Buffer.from(parts[1], 'base64').toString()
    );

    return {
      id: decoded.sub || decoded.tenant_id,
      userId: decoded.sub,
    };
  } catch (error) {
    console.error('Auth error:', error);
    return null;
  }
}
