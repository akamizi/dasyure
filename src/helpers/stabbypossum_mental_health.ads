package Stabbypossum_Mental_Health is

   function Is_Authenticated (Viewer_UID : String) return Boolean;

   function May_Enumerate_Contacts
     (Viewer_UID  : String;
      Account_UID : String) return Boolean;

   function Visible_Contact_Count
     (Viewer_UID : String;
      Real_Count : Natural) return Natural;

   function Visible_Post_Count
     (Viewer_UID      : String;
      Real_Count      : Natural;
      Followers_Count : Natural;
      Following_Count : Natural) return Natural;

   function Visible_Join_Date
     (Viewer_UID : String;
      Real_Date  : String) return String;

   function Visible_Instance_User_Count
     (Viewer_UID : String;
      Real_Count : Natural) return Natural;

   type NodeInfo_User_Metrics is record
      Total           : Natural;
      Active_Month    : Natural;
      Active_Halfyear : Natural;
   end record;

   function Visible_NodeInfo_User_Metrics
     (Viewer_UID           : String;
      Real_Total           : Natural;
      Real_Active_Month    : Natural;
      Real_Active_Halfyear : Natural) return NodeInfo_User_Metrics;

   type NodeInfo_Post_Metrics is record
      Total_Count : Natural;
      Daily_Count : Natural;
   end record;

   function Visible_NodeInfo_Post_Metrics
     (Viewer_UID   : String;
      Real_Count   : Natural;
      Instance_Key : String) return NodeInfo_Post_Metrics;

end Stabbypossum_Mental_Health;
