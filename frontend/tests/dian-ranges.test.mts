import assert from 'node:assert/strict';
import { test } from 'node:test';
import { parseRanges } from '../lib/dian/soap.ts';

const xml = `<s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope"><s:Body><GetNumberingRangeResponse xmlns="http://wcf.dian.colombia">
<GetNumberingRangeResult xmlns:b="http://schemas.datacontract.org/2004/07/NumberRangeResponseList">
<b:OperationCode>100</b:OperationCode><b:OperationDescription>Acción completada OK.</b:OperationDescription>
<b:ResponseList xmlns:c="http://schemas.datacontract.org/2004/07/NumberRangeResponse">
<c:NumberRangeResponse><c:ResolutionNumber>18760000001</c:ResolutionNumber><c:ResolutionDate>2019-01-19</c:ResolutionDate><c:Prefix>SETP</c:Prefix>
<c:FromNumber>990000000</c:FromNumber><c:ToNumber>995000000</c:ToNumber><c:ValidDateFrom>2019-01-19</c:ValidDateFrom><c:ValidDateTo>2030-01-19</c:ValidDateTo>
<c:TechnicalKey>fc8eac422eba16e22ffd8c6f94b3f40a6e38162c</c:TechnicalKey></c:NumberRangeResponse>
<c:NumberRangeResponse><c:ResolutionNumber>18764000002</c:ResolutionNumber><c:Prefix i:nil="true" xmlns:i="x"/><c:FromNumber>1</c:FromNumber><c:ToNumber>5000</c:ToNumber><c:TechnicalKey>abc</c:TechnicalKey></c:NumberRangeResponse>
</b:ResponseList></GetNumberingRangeResult></GetNumberingRangeResponse></s:Body></s:Envelope>`;

test('reads every authorised range with its technical key', () => {
  const r = parseRanges(xml);
  assert.equal(r.code, '100');
  assert.equal(r.ranges.length, 2);
  assert.deepEqual(r.ranges[0], { resolution: '18760000001', resolutionDate: '2019-01-19', prefix: 'SETP', from: '990000000', to: '995000000', validFrom: '2019-01-19', validTo: '2030-01-19', technicalKey: 'fc8eac422eba16e22ffd8c6f94b3f40a6e38162c' });
  assert.equal(r.ranges[1].prefix, '');
  assert.equal(r.ranges[1].from, '1');
});

test('a fault gives no ranges and the fault text', () => {
  const r = parseRanges('<s:Envelope><s:Body><s:Fault><s:Reason><s:Text xml:lang="en">Invalid security token</s:Text></s:Reason></s:Fault></s:Body></s:Envelope>');
  assert.equal(r.ranges.length, 0);
  assert.equal(r.fault, 'Invalid security token');
});
