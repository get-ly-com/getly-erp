import { cufeSelfTest, dianAmount } from '../lib/dian/cufe.ts';
console.log('cufe', cufeSelfTest(), dianAmount(1785000), dianAmount(12.345), dianAmount(0.1 + 0.2));
