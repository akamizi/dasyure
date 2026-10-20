with Stabbypossum_HTTP_Fields;
with Stabbypossum_HTTP_Strict_Helpers;
package Stabbypossum_HTTP_Request_Gate is
   function Decide
     (Method, Target : String; Headers : Stabbypossum_HTTP_Fields.List)
      return Stabbypossum_HTTP_Strict_Helpers.Http_Gate_Decision;
end Stabbypossum_HTTP_Request_Gate;
