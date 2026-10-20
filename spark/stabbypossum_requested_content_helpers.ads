package Stabbypossum_Requested_Content_Helpers with SPARK_Mode is
   pragma Pure;

   type Delivery_Action is
     (Refresh_Only, Reject_Content, Retry_Projection, Publish_Home);

   --  An ordinary cache refresh must never invent a new Home membership.
   --  Only an explicit local import request may create that membership.
   function Decide
     (Home_Requested : Boolean;
      Content_Valid : Boolean;
      Projection_Ready : Boolean) return Delivery_Action
   with Post =>
     Decide'Result =
       (if not Home_Requested then Refresh_Only
        elsif not Content_Valid then Reject_Content
        elsif not Projection_Ready then Retry_Projection
        else Publish_Home);
end Stabbypossum_Requested_Content_Helpers;
