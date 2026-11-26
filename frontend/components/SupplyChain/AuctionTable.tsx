import React from 'react';
export default function AuctionTable({auctions}: any) {
  return <table style={{width:'100%'}}><tbody>{auctions.map((a:any)=><tr key={a.id}><td>{a.po}</td><td>{a.supplier}</td><td>{a.price}</td></tr>)}</tbody></table>;
}
