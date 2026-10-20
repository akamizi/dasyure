with Stabbypossum_String_Helpers;
package body Stabbypossum_HTTP_Request_Gate is
   function Decide
     (Method, Target : String; Headers : Stabbypossum_HTTP_Fields.List)
      return Stabbypossum_HTTP_Strict_Helpers.Http_Gate_Decision
   is
      use Stabbypossum_HTTP_Fields;
      use Stabbypossum_HTTP_Strict_Helpers;
      Headers_Clean : Boolean := True;
   begin
      for Index in 1 .. Count (Headers) loop
         if Has_Control_Char (Get_Name (Headers, Index))
           or else Has_Control_Char (Get_Value (Headers, Index))
         then
            Headers_Clean := False;
            exit;
         end if;
      end loop;
      return Classify
        (Method_Allowed => Method in "GET" | "HEAD" | "POST" | "PUT" |
                                    "DELETE" | "OPTIONS" | "PATCH",
         URI_Length => Target'Length,
         Has_Host => Get_Values (Headers, "host") /= "",
         Header_Count => Count (Headers),
         Header_Bytes => Wire_Bytes (Headers),
         Headers_Clean => Headers_Clean,
         Framing_Clean =>
           Occurrences (Headers, "content-length") <= 1
           and then (Occurrences (Headers, "transfer-encoding") = 0
                     or else Occurrences (Headers, "content-length") = 0),
         Is_Websocket_Upgrade =>
           Stabbypossum_String_Helpers.Contains_ASCII_Case_Insensitive
             (Get_Values (Headers, "upgrade"), "websocket"));
   exception
      when others => return Stabbypossum_HTTP_Strict_Helpers.Reject_Malformed;
   end Decide;
end Stabbypossum_HTTP_Request_Gate;
