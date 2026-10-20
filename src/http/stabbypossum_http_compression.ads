with Stabbypossum_HTTP_Response;
with Stabbypossum_HTTP_Request;

package Stabbypossum_HTTP_Compression is
   function Finalize
     (Request  : Stabbypossum_HTTP_Request.Data;
      Response : Stabbypossum_HTTP_Response.Data) return Stabbypossum_HTTP_Response.Data;
end Stabbypossum_HTTP_Compression;
