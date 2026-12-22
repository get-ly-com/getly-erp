import { api } from './api';
import { humanCheckNeeded, passHumanCheck } from './humanCheck';

// Every screen that opens a company goes through here, so the robot check can't be missed on one of them.
export async function createCompany(name: string): Promise<{ id: string }> {
  if (await humanCheckNeeded()) {
    const { askHuman } = await import('@/components/HumanCheck');
    await passHumanCheck(await askHuman());
  }
  return api.post('/api/tenants', { name: name.trim() });
}
